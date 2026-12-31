// The reader alone, with nothing drawn: the phone and the watch draw a document with
// `WidgetNodeView`, and the hub, which draws none, judges what its mind writes with these same rules
// before it saves the slot's record (`HubWidgetTool`).
#if os(iOS) || os(watchOS) || os(macOS)
import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// A widget as a document the mind writes: one slot's layout, a tree of stacks, text, glyphs,
/// images, gauges and controls per widget family, kept in the app group as
/// `Surfaces/<slot>.json` (`SurfaceStore`) and drawn by the widget extension (`WidgetNodeView`).
///
/// It is read the way `LookDocument` reads `look.json`: field by field rather than through
/// `Codable`, which is all or nothing. A node of a kind nothing reads is dropped alone; a field of
/// a kept node that is absent, of the wrong kind or outside its range falls back to that field's
/// default and the node, its words and its children stand; a tree past its depth or its node
/// count is cut at the budget. Every refusal is a note naming the field as the document writes
/// it, because the notes are the whole of what `topo widget set` says back to the mind.
///
/// Two lengths are cut rather than refused, because the value cut is still most of what was
/// meant: a text past its length is drawn to its length, and a gauge's value past its bounds is
/// drawn at the bound. Both are notes.
///
/// Nothing decoded here can trap in a view: every number is finite and in its range, every name
/// is one of an enum's cases, every symbol is one the system has, and every colour is a `Theme`
/// token or a hex pair `Theme.Channels` reads, which `Theme.colour(light:dark:)` draws.
struct WidgetDocument: Equatable, Sendable {
    static let version = 1

    /// The slot's revision, the app's and never the mind's: assigned at `set`, one more than the
    /// slot's last, and carried by every control's tap so a tap on an old timeline is refused.
    var revision = 0
    /// A node tree per family. A family missing falls back to `default`, then to the app's own
    /// default widget.
    var families: [WidgetFamilyName: WidgetNode] = [:]
    var tint: WidgetColour?
    /// Past this the slot draws the app's default rather than a stale day.
    var until: Date?
    /// What a tap anywhere on the widget does that no control takes: a turn, opening Topo or
    /// opening a URL. Never a run or a request: the whole widget hands on a URL, not an intent.
    var tap: WidgetAction?
    /// How relevant the Smart Stack should take it to be, 0 to 1, until a step says otherwise.
    var relevance: Double?
    /// When the slot matters, any one of which makes it so: the watch's Smart Stack brings the
    /// slot up then, placed or not. The phone keeps it and draws nothing from it.
    var relevant: [WidgetRelevant] = []
    /// Where the phone's widget extension fetches the slot's drawing from, and how often it asks
    /// to (`SlotPoll`). The document it is a field of is the slot's own, drawn until a fetch
    /// answers and kept for its `tap`, its `until` and its controls' revision.
    var poll: WidgetPoll?
    /// The changes the document makes to itself through the day (`timeline`), in order of `at`.
    var steps: [WidgetStep] = []

    /// The tree drawn for `family`: its own, or the document's `default`, its texts cut to the
    /// family's limit, since `default` is read with the home screen's, and on `accessoryInline`
    /// drawn as that family's one line. The projection is not kept, so the document holds only
    /// what its budget counted. This is the tree as written, before any step.
    func tree(for family: WidgetFamilyName) -> WidgetNode? {
        if let own = families[family] { return own }
        guard let fallback = families[.default] else { return nil }
        return Self.projected(fallback, family)
    }

    /// The tree drawn for `family` at `date`: `tree(for:)` with every node a step at or before
    /// `date` names put in its place, the latest step's where two name one, the default's steps
    /// laid on the default before it is cut to a lock-screen family.
    func tree(for family: WidgetFamilyName, at date: Date) -> WidgetNode? {
        let source: WidgetFamilyName = families[family] == nil ? .default : family
        guard let base = families[source] else { return nil }
        var nodes: [String: WidgetNode] = [:]
        for step in steps where step.at <= date {
            nodes.merge(step.nodes[source] ?? [:]) { $1 }
        }
        let resolved = nodes.isEmpty ? base : base.replacing(nodes)
        return source == family ? resolved : Self.projected(resolved, family)
    }

    /// The moments after `date` at which a step changes what `family` draws, each with the tree
    /// drawn from it on.
    func stages(for family: WidgetFamilyName, after date: Date) -> [WidgetStage] {
        let source: WidgetFamilyName = families[family] == nil ? .default : family
        return steps.filter { $0.at > date && !($0.nodes[source] ?? [:]).isEmpty }.compactMap { step in
            tree(for: family, at: step.at).map { WidgetStage(at: step.at, node: $0) }
        }
    }

    /// How relevant the document is at `date`: what the latest step at or before it that scores
    /// says, or the document's own `relevance`.
    func relevance(at date: Date) -> Double? {
        steps.last { $0.at <= date && $0.relevance != nil }?.relevance ?? relevance
    }

    /// The moments after `date` at which a step changes how relevant the document is, each with
    /// the score from it on, whatever any family draws then.
    func scores(after date: Date) -> [WidgetScore] {
        var held = relevance(at: date)
        return steps.compactMap { step in
            guard step.at > date, let score = step.relevance, score != held else { return nil }
            held = score
            return WidgetScore(at: step.at, score: score)
        }
    }

    private static func projected(_ fallback: WidgetNode, _ family: WidgetFamilyName) -> WidgetNode {
        guard family.isAccessory else { return fallback }
        let cut = fallback.cuttingTexts(to: family.textLimit)
        return family == .accessoryInline ? cut.inlined().0 : cut
    }

    /// The id a whole widget's tap goes by in a cue or a `topo://` URL, which no control's id can be.
    static let wholeTap = "_tap"


    /// Every control in the document, by id: what a tap's intent is looked up in.
    var controls: [String: WidgetControl] {
        var found: [String: WidgetControl] = [:]
        for family in WidgetFamilyName.allCases {
            families[family]?.walk { node in
                if let control = node.control { found[control.id] = control }
            }
        }
        return found
    }

    /// The words of the turn a tap on control `id` of `slot` sends, from this document: its
    /// `turn` action's `say`, or `tapped <id>`, a toggle's new state after it; `wholeTap` is the
    /// whole widget's own tap. Nil when the document has no turn by that id. A Live Activity's
    /// buttons (`ActivitySlot`) say it was the activity's.
    func turn(slot: String, control id: String, turningOn: Bool?) -> String? {
        let from = ActivitySlot.slot(stored: slot).map { "activity \($0)" } ?? "widget \(slot)"
        guard id != Self.wholeTap else {
            guard case .turn(let say)? = tap else { return nil }
            return "\(from): " + (say ?? "tapped the widget")
        }
        if let control = controls[id] {
            guard case .turn(let say) = control.action else { return nil }
            var words = say ?? "tapped \(id)"
            if control.kind == .toggle { words += (turningOn ?? !control.on) ? " on" : " off" }
            return "\(from): \(words)"
        }
        return nil
    }

    /// The URL a tap on control `id` opens, from this document, `wholeTap` being the whole widget's
    /// own tap. Nil when the document has no `url` action by that id.
    func url(control id: String) -> URL? {
        guard case .url(let text)? = id == Self.wholeTap ? tap : controls[id]?.action else { return nil }
        return URL(string: text)
    }

    // MARK: Budgets

    static let byteLimit = 16 * 1024
    static let nodeLimit = 64
    static let depthLimit = 6
    static let imageLimit = 4
    /// A shape's or an image's `width` and `height`, in points.
    static let sides: ClosedRange<Double> = 0.5...400
    static let controlLimit = 6
    static let slotLimit = 12
    static let textLimit = 200
    static let accessoryTextLimit = 60
    static let sayLimit = 200
    static let labelLimit = 60
    static let relevantLimit = 4
    /// The steps a `timeline` holds: a day at half-hours.
    static let stepLimit = 48
    /// The least time between two steps: WidgetKit asks a provider for entries about 5 minutes
    /// apart at least (Apple, *Keeping a widget up to date*).
    static let stepSpacing: TimeInterval = 5 * 60
    static let seriesLimit = 4
    /// A series' points, or a band's.
    static let pointLimit = 100
    /// A chart's markers, and the labels of one of its axes.
    static let markLimit = 8
    /// The largest number a chart draws either way, so its ranges are finite and a kept one reads
    /// back the same: a billion, which seconds since 1970 are past.
    static let chartBound = 1e9
    static let markTextLimit = 16
    /// The lengths an axis's ticks may be, in points, and the length `"ticks": true` draws.
    static let tickLengths: ClosedRange<Double> = 1...12
    static let tickLength: Double = 4
    /// The narrowest range a chart's axis keeps; one narrower is widened to 1 about its middle,
    /// or at the bound to the 1 that ends there.
    static let chartLeastSpan = 1e-6

    /// A slot's name and a control's id: `[a-z0-9-]{1,32}`.
    static func isName(_ text: String) -> Bool {
        (1...32).contains(text.count) && text.unicodeScalars.allSatisfy {
            ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-"
        }
    }

    /// A slot the mind may write: a name that does not start with `_`, which is the app's own.
    static func isSlot(_ text: String) -> Bool { isName(text) }

    // MARK: Reading

    /// Who wrote the text being read. The mind never names a revision; the app's own copy, read
    /// back from the app group, always does.
    enum Source: Sendable { case mind, store }

    /// What a read found.
    enum State: Equatable, Sendable {
        /// The document was read, and this many nodes were kept.
        case read(nodes: Int)
        /// Nothing could be read, and this is why.
        case unreadable(String)
    }

    struct Reading: Equatable, Sendable {
        var document: WidgetDocument
        var state: State
        /// Every refusal, in the order the document was walked. Empty is a document taken whole.
        var notes: [String] = []
        /// What was taken whole as written but would draw better written otherwise, which is not a
        /// refusal: a chart's x axis stretched past its lines.
        var advice: [String] = []

        var readable: Bool { if case .read = state { true } else { false } }
    }

    /// `polled` reads a document a slot's poll fetched (`SlotPoll`): as the mind's, held to the
    /// byte budget with no revision read, and with nothing a tap or the slot's own timeline is
    /// judged by, since those are the slot's set document's: a control, `tap`, `until`, `timeline`,
    /// `relevant` and `poll` are refused with a note, and so is an image, since a polled document
    /// has no slot of images of its own.
    static func read(_ text: String, from source: Source = .mind, polled: Bool = false) -> Reading {
        let empty = WidgetDocument()
        // The kept copy is the app's own writing of a document already judged, so only the
        // mind's is held to the byte budget; the node budgets bound both.
        guard source == .store || text.utf8.count <= byteLimit else {
            return Reading(document: empty, state: .unreadable("is \(text.utf8.count) bytes, over the \(byteLimit / 1024) KB a document holds"))
        }
        guard let parsed = try? JSONSerialization.jsonObject(with: Data(text.utf8)) else {
            return Reading(document: empty, state: .unreadable("is not JSON"))
        }
        guard let root = parsed as? [String: Any] else {
            return Reading(document: empty, state: .unreadable("is not a JSON object"))
        }
        if let version = root["version"] {
            guard let number = version as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  number.doubleValue == Double(Self.version) else {
                return Reading(document: empty, state: .unreadable("is version \(version), and this app reads version \(Self.version)"))
            }
        }
        let reader = WidgetReader(source: source)
        reader.polled = polled
        let document = reader.document(root)
        guard !document.families.isEmpty else {
            return Reading(document: document, state: .unreadable("draws no family: \(reader.notes.first ?? "families is missing")"),
                           notes: reader.notes)
        }
        return Reading(document: document, state: .read(nodes: reader.nodes), notes: reader.notes, advice: reader.advice)
    }
}

/// One change a document makes to itself at a moment: from `at` on, each node a step names by
/// id is drawn as the step's node in its place.
struct WidgetStep: Equatable, Sendable {
    var at: Date
    /// Per family, the node drawn for each id from `at` on: that family's node read again with
    /// the step's fields laid over it, so each is judged as the tree's own nodes are.
    var nodes: [WidgetFamilyName: [String: WidgetNode]] = [:]
    /// The fields the step sets, by id, as written (those a step may set, of ids a node took),
    /// as JSON with sorted keys: what the kept copy writes back, judged again at each read.
    var set = "{}"
    /// How relevant the document is from `at` until a later step says otherwise, or nil for a step
    /// that leaves it as it was.
    var relevance: Double?
}

/// What a family draws from a step's moment on (`WidgetDocument.stages`).
struct WidgetStage: Equatable, Sendable {
    var at: Date
    var node: WidgetNode
}

/// How relevant a document is from a step's moment on (`WidgetDocument.scores`).
struct WidgetScore: Equatable, Sendable {
    var at: Date
    var score: Double
}

// MARK: The timeline's moments

/// The moments a family's timeline is drawn at, besides now and `until`: the provider's, on the
/// phone and the watch, and what `topo widget set` says of them on the phone's mind and the hub's.
enum WidgetTimeline {
    /// The most entries one timeline holds. WidgetKit archives every entry's view, in light and
    /// in dark, and chronod refuses a timeline whose archive passes `WidgetArchive.ceiling`, which
    /// leaves the widget its grey placeholder with nothing logged by Topo (#1015). The reader
    /// counts a tree with a mark, minutes or steps at up to this many entries and cuts what would
    /// take its estimated archive past `WidgetArchive.budget` (#1019).
    static let entryLimit = WidgetArchive.entryLimit

    /// How often a caret's entries are made, and how far ahead: a five-minute step is a caret
    /// that moves a hair at a time on a bar a few hundred points wide, and as far ahead as leaves
    /// an entry now and one at `until` within `entryLimit`, after which the provider is asked again.
    static let markStep: TimeInterval = 5 * 60
    static let markHorizon: TimeInterval = markStep * Double(entryLimit - 2)

    /// How many entries texts counting `minutes` are given before the provider is asked again: as
    /// many as leave an entry now and one at `until` within `entryLimit`, half an hour of one time.
    static let minuteEntries = entryLimit - 2
    /// Where every time's minutes do not fit in `minuteEntries`, how many of the times still ahead,
    /// the soonest first, have an entry at each of theirs. One past these is drawn afresh at the
    /// others' entries, so it lags by under a minute.
    static let minuteTimes = 3

    /// How long a score with no later one, in a document with no `until`, is offered to the Smart
    /// Stack: `TimelineEntryRelevance.duration` is the seconds after an entry's date in which the
    /// stack may turn to the widget, so a score that is given none may never be acted on.
    static let scoreHold: TimeInterval = 24 * 60 * 60

    struct Plan: Equatable, Sendable {
        /// After now and before `until`, in order.
        var moments: [Date] = []
        /// When the provider is asked again, or nil for only when the app reloads it.
        var refresh: Date?
    }

    /// The moments of a timeline drawing `node` from `now`: while a progress bar's mark runs, one
    /// every `markStep` up to the last mark's end or `markHorizon`; while a text counts the minutes
    /// to a time ahead, one at each moment its number changes (`minuteMoments`); and one at each
    /// of `steps`, the moments a step of the document changes what is drawn or how relevant it is. Together past what
    /// `entryLimit` leaves beside now and `until` they are cut there, the earliest kept, so what
    /// is kept is a stretch of time drawn whole; the provider is asked again at the earliest of
    /// the caret's last entry, the last of minutes cut at `minuteEntries` and the last moment kept
    /// of a cut, and a step past it is drawn by the timeline that reload makes.
    static func plan(_ node: WidgetNode, steps: [Date], now: Date, until: Date?) -> Plan {
        var moments: Set<Date> = []
        var refresh: Date?
        if let end = markEnd(node, after: now) {
            let stop = min(end, now + markHorizon, until ?? .distantFuture)
            var moment = now + markStep
            while moment < stop {
                moments.insert(moment)
                moment += markStep
            }
            // The window's end, or the horizon, is its own entry, so the caret reaches the end of
            // the bar and moves on to the horizon whenever the reload comes; `until` has its own.
            if stop < (until ?? .distantFuture) { moments.insert(stop) }
            refresh = stop
        }
        let minutes = minuteMoments(node, after: now, before: until ?? .distantFuture)
        moments.formUnion(minutes)
        if minutes.count == minuteEntries, let last = minutes.last { refresh = min(refresh ?? last, last) }
        moments.formUnion(steps.filter { $0 > now && $0 < (until ?? .distantFuture) })
        // The moments are cut, the entry now and the one at `until` always kept, so the default is
        // drawn at `until` whether or not a reload comes first.
        var kept = moments.sorted()
        let room = entryLimit - 1 - (until == nil ? 0 : 1)
        if kept.count > room {
            kept.removeLast(kept.count - room)
            if let last = kept.last { refresh = min(refresh ?? last, last) }
        }
        return Plan(moments: kept, refresh: refresh)
    }

    /// The moments after `now` and before `end` at which a text drawn as `minutes` changes, in
    /// order: every one of every time's when they fit in `minuteEntries`, and otherwise that many of
    /// the soonest `minuteTimes` times still ahead at each.
    static func minuteMoments(_ node: WidgetNode, after now: Date, before end: Date) -> [Date] {
        var times: Set<Date> = []
        node.walk { each in
            if case .text(let text) = each, text.dateStyle == .minutes, let date = text.date { times.insert(date) }
        }
        let soonest = times.sorted()
        func moments(of count: Int) -> [Date] {
            var moments: [Date] = []
            var moment = now
            while moments.count < minuteEntries,
                  let next = soonest.lazy.compactMap({ WidgetNode.Text.nextMinute(to: $0, after: moment) }).prefix(count).min(),
                  next < end {
                moments.append(next)
                moment = next
            }
            return moments
        }
        let every = moments(of: soonest.count)
        return every.count < minuteEntries ? every : moments(of: minuteTimes)
    }

    /// The latest end of a mark still running after `now` in `node`, or nil.
    static func markEnd(_ node: WidgetNode, after now: Date) -> Date? {
        var end: Date?
        node.walk { each in
            if case .progress(let progress) = each, let mark = progress.mark, mark.to > now {
                end = max(end ?? mark.to, mark.to)
            }
        }
        return end
    }

    /// What `topo widget set` says of a document's steps at `now`, when the first timeline of a
    /// family ends before its last step: how far the steps run, how far that timeline reaches and
    /// that what follows waits on WidgetKit's reloads. Nil when every family's first timeline
    /// holds all its steps. The family said is the one whose first timeline ends soonest.
    static func advice(_ document: WidgetDocument, now: Date) -> String? {
        let until = document.until.flatMap { $0 > now ? $0 : nil }
        var soonest: (family: WidgetFamilyName, reach: Date)?
        var last: Date?
        for family in WidgetFamilyName.allCases where document.families[family] != nil {
            let moments = Set(document.stages(for: family, after: now).map(\.at) + document.scores(after: now).map(\.at))
            let steps = moments.sorted().filter { $0 < (until ?? .distantFuture) }
            guard let final = steps.last, let node = document.tree(for: family, at: now) else { continue }
            last = max(last ?? final, final)
            let made = Self.plan(node, steps: steps, now: now, until: until)
            guard let reach = made.moments.last, reach < final else { continue }
            if soonest == nil || reach < soonest!.reach { soonest = (family, reach) }
        }
        guard let soonest, let last else { return nil }
        let stamp = WidgetReader.dates
        return "timeline: its steps run to \(stamp.string(from: last)), and a widget's timeline holds \(entryLimit) entries, so \(soonest.family.rawValue)'s first, with its caret's and minutes' moments, reaches \(stamp.string(from: soonest.reach)); each step after that is drawn once WidgetKit reloads it, which it does about 40 to 70 times a day"
    }
}

// MARK: The values

/// A slot's poll: the https URL the phone's widget extension fetches the slot's document from,
/// and how often it asks to, in minutes, which the system grants within its budget.
struct WidgetPoll: Equatable, Sendable {
    var url: String
    var every: Int

    static let urlLimit = 512
    static let minutes: ClosedRange<Int> = 5...1440
    static let everyDefault = 15
    /// The whole of one fetch, inside the extension's timeline call (`SlotPoll`): WidgetKit
    /// documents no bound on that call, only that the system may stop an extension that takes
    /// too long, and a fetch cut short keeps the last document, so a slow server costs freshness
    /// and never a drawing.
    static let deadline: Duration = .seconds(8)

    /// Why `url` is not one a slot polls, or nil: https alone (App Transport Security refuses
    /// anything else in the extension), a host, on one line, at most `urlLimit` characters, and
    /// no user or password, since a poll carries no secret.
    static func refusal(_ url: String) -> String? {
        guard url.count <= urlLimit else { return "is \(url.count) characters, over the \(urlLimit) a poll's URL may be" }
        guard !url.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }) else {
            return "is not one line with no spaces"
        }
        guard let components = URLComponents(string: url), let scheme = components.scheme else { return "is not a URL" }
        guard scheme.lowercased() == "https" else { return "is \(scheme), and a poll is https alone" }
        guard let host = components.host, !host.isEmpty else { return "names no host" }
        guard !ControlRequest.hasUserinfo(url) else { return "carries a user or a password, and a poll carries no secret" }
        return nil
    }
}

/// One context in which a slot matters, as RelevanceKit names them. A context the running
/// watchOS lacks is skipped there, not refused here.
enum WidgetRelevant: Equatable, Sendable {
    /// Between two times, `to` after `from`.
    case dates(from: Date, to: Date)
    /// One of the places the system infers, which asks the person for no location permission.
    case place(Place)
    /// Within `radius` metres of a point.
    case near(latitude: Double, longitude: Double, radius: Double)
    case sleep(Sleep)
    /// While headphones are connected.
    case headphones

    enum Place: String, CaseIterable, Sendable { case home, work, school, commute }
    enum Sleep: String, CaseIterable, Sendable { case bedtime, wakeup }

    static let radii: ClosedRange<Double> = 50...50_000

    var json: [String: Any] {
        switch self {
        case .dates(let from, let to):
            ["from": WidgetReader.dates.string(from: from), "to": WidgetReader.dates.string(from: to)]
        case .place(let place): ["place": place.rawValue]
        case .near(let latitude, let longitude, let radius): ["near": ["lat": latitude, "lon": longitude, "radius": radius]]
        case .sleep(let sleep): ["sleep": sleep.rawValue]
        case .headphones: ["headphones": true]
        }
    }
}

/// A family by the name WidgetKit gives it, and `default`, the tree a family without its own
/// takes. `accessoryCorner` is the watch's alone.
enum WidgetFamilyName: String, CaseIterable, Sendable {
    case systemSmall, systemMedium, systemLarge
    /// An iPad's alone: an iPhone's Home Screen offers no widget of this size.
    case systemExtraLarge
    case accessoryCircular, accessoryRectangular, accessoryInline, accessoryCorner
    case `default`

    /// A family drawn on a lock screen or a watch face, where the phone may be locked.
    var isAccessory: Bool { rawValue.hasPrefix("accessory") }
    /// The Home Screen's families.
    static let homeScreen: [WidgetFamilyName] = [.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge]

    /// A family drawn on a lock screen or a watch face, and on its behalf `default`'s tree when
    /// it draws there.
    var textLimit: Int { isAccessory ? WidgetDocument.accessoryTextLimit : WidgetDocument.textLimit }
}

/// A colour a document names: one of `Theme`'s tokens, or a light and a dark hex.
enum WidgetColour: Equatable, Sendable {
    case token(Token)
    case hex(light: String, dark: String)

    enum Token: String, CaseIterable, Sendable {
        case primary, secondary, highlight, signal, onPrimary, onSecondary
        case background, surface, border, text, textMuted
        /// Nothing: as a document's `tint`, no background of Topo's own (`containerBackground`
        /// over `Color.clear`, iOS 17 on). What shows behind it is WidgetKit's, which can keep a
        /// backing of its own (black in dark appearance on a full-colour Home Screen), so the
        /// wallpaper is not promised. Widgets are not given the wallpaper to blur, so there is no
        /// frosted one.
        case clear
    }

    /// As a tool's option writes it: a token, a hex, or `LIGHT/DARK`.
    init?(option text: String) {
        let pair = text.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        self.init(pair.count == 2 ? pair : text as Any)
    }

    var option: String {
        switch self {
        case .token(let token): token.rawValue
        case .hex(let light, let dark): light == dark ? light : "\(light)/\(dark)"
        }
    }

    /// As a document writes it.
    var json: Any {
        switch self {
        case .token(let token): token.rawValue
        case .hex(let light, let dark): light == dark ? light : [light, dark]
        }
    }

    init?(_ value: Any) {
        if let text = value as? String {
            if let token = Token(rawValue: text) { self = .token(token); return }
            guard Theme.Channels(text) != nil else { return nil }
            self = .hex(light: text, dark: text)
            return
        }
        guard let pair = value as? [Any], pair.count == 2,
              let light = pair[0] as? String, let dark = pair[1] as? String,
              Theme.Channels(light) != nil, Theme.Channels(dark) != nil else { return nil }
        self = .hex(light: light, dark: dark)
    }
}

/// What a control does when tapped, as the mind wired it: a widget's control, or a control slot's
/// whole document (`ControlAction`).
enum WidgetAction: Equatable, Sendable {
    /// Cue a turn: `widget <slot>: <say>`, or `widget <slot>: tapped <id>` with nothing to say; a
    /// Live Activity's says `activity <slot>`.
    case turn(say: String?)
    /// Bring the app forward, no turn.
    case open
    /// Any one `topo` call, run in the app with no turn.
    case run([String])
    /// One HTTP request, made by the app with no turn.
    case request(ControlRequest)
    /// Open a URL: a page, another app, or a Shortcut (`shortcuts://run-shortcut?name=…`), with
    /// Topo continuing in the foreground first, since only an app in front opens one.
    case url(String)

    var kind: String {
        switch self {
        case .turn: "turn"
        case .open: "open"
        case .run: "run"
        case .request: "request"
        case .url: "url"
        }
    }

    var json: [String: Any] {
        switch self {
        case .turn(let say): say.map { ["kind": "turn", "say": $0] } ?? ["kind": "turn"]
        case .open: ["kind": "open"]
        case .run(let argv): ["kind": "run", "topo": argv]
        case .request(.one(let form)): form.json.merging(["kind": "request"]) { $1 }
        case .request(.toggle(let on, let off)): ["kind": "request", "on": on.json, "off": off.json]
        case .url(let url): ["kind": "url", "url": url]
        }
    }

    /// Why `argv` is not a `topo` call at all, or nil when it is one. Nothing is refused for what
    /// it does: each call is judged by its own tool's argument reader (`WidgetRunJudge`), and one
    /// that touches something sensitive asks for the phone to be unlocked (`unlockReason`).
    static func refusal(_ argv: [String]) -> String? {
        guard let first = argv.first else { return "names no topo call" }
        guard !first.isEmpty, !first.hasPrefix("-") else { return "names \(first), which is not a tool" }
        return nil
    }

    /// The tools whose every call asks for the phone to be unlocked before a widget runs it: each
    /// reads the person's private data or a secret, or hands one out, or changes what the mind
    /// keeps or sends (a control's secret, the conversation's threads, a Thing's place). A widget can be on the
    /// lock screen, where anyone holding the phone can tap it.
    static let unlockTools: Set<String> = ["secret", "contacts", "location", "calendar", "log", "perf", "screen",
                                          "photos", "files", "github", "maps", "context", "control", "thing"]
    /// A lock's or a garage door's target by the short names `topo home` gives them (`HomeNames`):
    /// a lock's target is `lock`. A target named by id is resolved against HomeKit at `set` and at
    /// the tap (`HomeTool.unlockTargets`).
    static let unlockCharacteristics: Set<String> = ["lock", "lock-target-state", "target-door-state"]

    /// Why a tap of this action asks for the phone to be unlocked first, from the action alone, or
    /// nil when it runs straight away: any request, a run of one of `unlockTools`, and a `home set`
    /// of a lock's or a door's target by its short name.
    var unlockReason: String? {
        switch self {
        case .request:
            return "makes a request, which may carry a secret"
        case .run(let argv):
            guard let tool = argv.first else { return nil }
            if Self.unlockTools.contains(tool) { return "runs topo \(tool), which reads private data or a secret" }
            if argv.starts(with: ["home", "set"]), argv.count > 3, Self.unlockCharacteristics.contains(argv[3].lowercased()) {
                return "sets \(argv[3]), a lock's or a door's target"
            }
            return nil
        case .turn, .open, .url:
            return nil
        }
    }

    /// The tools whose every call puts something up on the screen for the person, which only Topo in
    /// front can do: `files` (its one call, `pick`, puts up the phone's file picker). A tap made in
    /// the background runs none of them; it continues in the foreground and is made again there
    /// (`needsFront`). A call that only asks a permission is not here: `PermissionBroker.unasked`
    /// brings that one forward when it would ask.
    static let frontTools: Set<String> = ["files"]

    /// Whether a tap of this action runs only with Topo in front: a run of one of `frontTools`.
    var needsFront: Bool {
        guard case .run(let argv) = self, let tool = argv.first else { return false }
        return Self.frontTools.contains(tool)
    }

    static let urlLimit = 2048

    /// A `url` action's URL, or why it is not one: text with a scheme, on one line, at most
    /// `urlLimit` characters, carrying no user or password (which the document would keep).
    static func url(_ raw: Any?) -> (url: String?, why: String?) {
        guard let text = raw as? String else { return (nil, "is not text") }
        guard text.count <= urlLimit else { return (nil, "is \(text.count) characters, over the \(urlLimit) a URL holds") }
        guard !text.contains(where: { $0.isNewline || $0.isWhitespace }),
              let parsed = URL(string: text), let scheme = parsed.scheme, !scheme.isEmpty else {
            return (nil, "is not a URL with a scheme (https://…, shortcuts://run-shortcut?name=…)")
        }
        guard !ControlRequest.hasUserinfo(text) else { return (nil, "carries a user or password, which the document would keep") }
        return (text, nil)
    }
}

/// A control's `request`: a button's one form, or a toggle's two, one for each state asked for.
/// The widgets' and the controls' both (`ControlRequest.read`): every form was judged by the
/// reader (Review Focus 12); what it may never keep is `ControlRequest.perform`'s (13).
enum ControlRequest: Equatable, Sendable {
    case one(Form)
    case toggle(on: Form, off: Form)

    static let methods = ["GET", "POST", "PUT", "PATCH", "DELETE"]
    static let urlLimit = 2048
    static let headerLimit = 16
    /// A header's name or value, in bytes.
    static let headerByteLimit = 1024
    static let bodyByteLimit = 8 * 1024
    /// The headers that carry a credential, whose whole value has to be one secret's reference,
    /// the secret holding all of it (`Bearer <token>` included), so nothing literal sits beside it.
    static let credentialHeaders: Set<String> = ["authorization", "cookie", "proxy-authorization", "x-api-key", "x-auth-token", "api-key"]
    /// `${secret:<name>}`, a reference to a control secret the app resolves at the tap.
    static var reference: Regex<(Substring, Substring)> { /\$\{secret:([A-Za-z0-9_.-]{1,64})\}/ }

    /// Whether `url` carries userinfo (`user:password@host`, or an empty `@` before the host).
    static func hasUserinfo(_ url: String) -> Bool {
        guard let components = URLComponents(string: url) else { return false }
        return components.user != nil || components.password != nil
    }

    struct Form: Hashable, Sendable {
        var method: String
        var url: String
        /// In the order the reader sorted them, which is the order they are sent in.
        var headers: [Header] = []
        var body: String?

        var json: [String: Any] {
            var object: [String: Any] = ["method": method, "url": url]
            if !headers.isEmpty { object["headers"] = Dictionary(uniqueKeysWithValues: headers.map { ($0.name, $0.value) }) }
            if let body { object["body"] = body }
            return object
        }

        /// The secret names the form refers to, in its headers and body.
        var secrets: Set<String> {
            Set((headers.map(\.value) + [body].compactMap { $0 }).flatMap { text in
                text.matches(of: ControlRequest.reference).map { String($0.output.1) }
            })
        }
    }

    struct Header: Hashable, Sendable {
        var name: String
        var value: String
    }

    /// Every form the request may send.
    var forms: [Form] {
        switch self {
        case .one(let form): [form]
        case .toggle(let on, let off): [on, off]
        }
    }

    /// The form a tap sends: a toggle's for the state asked for, or the opposite of `on` when none was.
    func form(turningOn: Bool?, on: Bool) -> Form {
        switch self {
        case .one(let form): form
        case .toggle(let whenOn, let whenOff): (turningOn ?? !on) ? whenOn : whenOff
        }
    }

    // MARK: Reading

    /// The first rule a request broke: the field, from the action (`url`, `on.headers.Authorization`),
    /// and why.
    struct Refusal: Error, Equatable {
        var key: String
        var why: String
    }

    /// A `request` action read whole, as the widgets' and the controls' readers both take it: a
    /// button's one form, whose fields are the action's own, or a toggle's `on` and `off` forms,
    /// both needed. `besides` are the action's other fields (`kind`). One form refused refuses
    /// the action.
    static func read(_ object: [String: Any], toggle: Bool, besides: Set<String>) throws(Refusal) -> ControlRequest {
        if !toggle {
            let fields: Set<String> = besides.union(["method", "url", "headers", "body"])
            if let key = object.keys.sorted().first(where: { !fields.contains($0) }) {
                throw Refusal(key: key, why: "is not a field of a button's request")
            }
            return .one(try form(object, at: nil, strict: false))
        }
        if let key = object.keys.sorted().first(where: { !besides.union(["on", "off"]).contains($0) }) {
            throw Refusal(key: key, why: "is not a field of a toggle's request, which is an on and an off form")
        }
        var forms: [Form] = []
        for state in ["on", "off"] {
            guard let form = object[state] as? [String: Any] else {
                throw Refusal(key: state, why: "is not a request form, and a toggle's request needs one for on and one for off")
            }
            forms.append(try self.form(form, at: state, strict: true))
        }
        return .toggle(on: forms[0], off: forms[1])
    }

    /// One request form, or the first rule it broke (Review Focus 12).
    private static func form(_ object: [String: Any], at path: String?, strict: Bool) throws(Refusal) -> Form {
        func refuse(_ key: String, _ why: String) -> Refusal { Refusal(key: path.map { "\($0).\(key)" } ?? key, why: why) }
        if strict, let key = object.keys.sorted().first(where: { !["method", "url", "headers", "body"].contains($0) }) {
            throw refuse(key, "is not a field of a request form")
        }
        guard let url = object["url"] as? String else { throw refuse("url", "is not text") }
        guard url.count <= urlLimit else { throw refuse("url", "is \(url.count) characters, over the \(urlLimit) a request's holds") }
        guard let parsed = URL(string: url), let scheme = parsed.scheme?.lowercased(), ["http", "https"].contains(scheme) else {
            throw refuse("url", "is not an http or https URL")
        }
        guard let host = parsed.host(), !host.isEmpty else { throw refuse("url", "names no host") }
        guard !hasUserinfo(url) else {
            throw refuse("url", "carries a user or password, which the document would keep; name a secret in a header instead")
        }
        var body: String?
        if let raw = object["body"] {
            guard let text = raw as? String else { throw refuse("body", "is not text") }
            guard text.utf8.count <= bodyByteLimit else {
                throw refuse("body", "is \(text.utf8.count) bytes, over the \(bodyByteLimit / 1024) KB a request's holds")
            }
            body = text
        }
        let method: String
        if let raw = object["method"] {
            guard let text = raw as? String, methods.contains(text) else {
                throw refuse("method", "is not one of \(methods.joined(separator: ", "))")
            }
            method = text
        } else {
            // A body defaults to POST, which the transport never resends (Review Focus 13).
            method = body == nil ? "GET" : "POST"
        }
        var headers: [Header] = []
        if let raw = object["headers"] {
            guard let table = raw as? [String: Any] else { throw refuse("headers", "is not an object of names and values") }
            guard table.count <= headerLimit else {
                throw refuse("headers", "holds \(table.count) headers, over the \(headerLimit) a request holds")
            }
            for name in table.keys.sorted() {
                guard let value = table[name] as? String else { throw refuse("headers.\(name)", "is not text") }
                guard isToken(name), name.utf8.count <= headerByteLimit else {
                    throw refuse("headers", "names a header that is not an HTTP token of at most \(headerByteLimit) bytes")
                }
                guard !value.contains(where: \.isNewline), value.utf8.count <= headerByteLimit else {
                    throw refuse("headers.\(name)", "holds a line break or is over \(headerByteLimit) bytes")
                }
                if credentialHeaders.contains(name.lowercased()), value.wholeMatch(of: reference) == nil {
                    throw refuse("headers.\(name)", "carries a credential, whose whole value is one ${secret:<name>} and nothing else; the secret holds all of it, Bearer and the token included")
                }
                headers.append(Header(name: name, value: value))
            }
        }
        return Form(method: method, url: url, headers: headers, body: body)
    }

    /// An HTTP token (RFC 9110): one or more of the letters, digits and ``!#$%&'*+-.^_`|~``.
    static func isToken(_ name: String) -> Bool {
        !name.isEmpty && name.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || "!#$%&'*+-.^_`|~".unicodeScalars.contains(scalar))
        }
    }
}

/// A button, a toggle or a link: an id the mind names, a label, and what it does.
struct WidgetControl: Equatable, Sendable {
    enum Kind: String, Sendable { case button, toggle, link }
    var kind: Kind
    var id: String
    /// Text and glyphs only.
    var label: [WidgetNode]
    var action: WidgetAction
    /// The state a toggle draws; a toggle's `run` gets `on` or `off`, the new state, appended.
    var on = false
    /// Whether a tap asks for the phone to be unlocked (Face ID or the passcode) before it runs:
    /// asked for by the document (`"unlock": true`), by the action itself (`unlockReason`), or
    /// found by `WidgetRunJudge` at `set` (a lock's target named by id).
    var unlock = false

    /// The argv a tap runs: a toggle's with the new state appended.
    func argv(turningOn: Bool? = nil) -> [String]? {
        guard case .run(let argv) = action else { return nil }
        guard kind == .toggle else { return argv }
        return argv + [(turningOn ?? !on) ? "on" : "off"]
    }

    /// The request a tap sends, as `argv(turningOn:)` chooses a run's call.
    func request(turningOn: Bool? = nil) -> ControlRequest.Form? {
        guard case .request(let request) = action else { return nil }
        return request.form(turningOn: turningOn, on: on)
    }
}

/// What a document marks a node as, beside what it draws. `private`: a value the system redacts
/// where it draws the widget under the privacy reason (a locked phone), its label and the layout
/// standing. `accent`: the widget's hero, which an accented watch face draws in a colour of its own;
/// a tinted or clear Home Screen draws it and the rest in one. A stack's marks cover everything
/// under it.
struct WidgetMarks: Equatable, Sendable {
    var `private` = false
    var accent = false

    /// These marks with a parent's: a mark set above is never taken back below, as the system
    /// keeps a view in the accented group whatever its subviews say.
    func under(_ parent: WidgetMarks) -> WidgetMarks {
        WidgetMarks(private: `private` || parent.private, accent: accent || parent.accent)
    }
}

indirect enum WidgetNode: Equatable, Sendable {
    case stack(Stack)
    case text(Text)
    case glyph(Glyph)
    case image(Image)
    case gauge(Gauge)
    case progress(Progress)
    case shape(Shape)
    case chart(Chart)
    case topo(Pose)
    case spacer(min: Double)
    case divider
    case control(WidgetControl)

    struct Stack: Equatable, Sendable {
        enum Axis: String, Sendable { case vstack, hstack, zstack }
        var axis: Axis
        var children: [WidgetNode] = []
        var spacing: Double?
        var alignment: String = "center"
        var marks = WidgetMarks()

        static func alignments(_ axis: Axis) -> [String] {
            switch axis {
            case .vstack: ["leading", "center", "trailing"]
            case .hstack: ["top", "center", "bottom", "firstTextBaseline", "lastTextBaseline"]
            case .zstack: ["topLeading", "top", "topTrailing", "leading", "center", "trailing",
                           "bottomLeading", "bottom", "bottomTrailing"]
            }
        }
    }

    struct Text: Equatable, Sendable {
        enum Style: String, CaseIterable, Sendable {
            case largeTitle, title, title2, title3, headline, body, callout, subheadline, footnote, caption, caption2
        }
        enum Weight: String, CaseIterable, Sendable {
            case ultraLight, thin, light, regular, medium, semibold, bold, heavy, black
        }
        enum Design: String, CaseIterable, Sendable { case `default`, rounded, monospaced, serif }
        /// `minutes` is the app's own, drawn afresh by the provider's entries; the system ticks the rest.
        enum DateStyle: String, CaseIterable, Sendable { case relative, timer, time, date, minutes }

        var text = ""
        var style: Style = .body
        var weight: Weight?
        var design: Design = .default
        var colour: WidgetColour?
        var lines: Int?
        var date: Date?
        var dateStyle: DateStyle = .relative
        /// What `minutes` draws once the date has come, in place of 0.
        var past: String?
        /// The time now in a named zone, which the system keeps current by itself; a text has a
        /// clock or a date, not both.
        var clock: Clock?

        /// A clock: the time in `zone`, to the minute, in one of a few fixed formats.
        struct Clock: Equatable, Sendable {
            enum Format: String, CaseIterable, Sendable {
                case hours24 = "HH:mm", hours24Short = "H:mm", hours12 = "h:mm a", hours12Bare = "h:mm"
            }
            var zone: TimeZone
            var format: Format = .hours24

            /// A zone this system names: an IANA name it makes a zone of (`Region/City`, an `Etc/`
            /// zone, or one it lists), or UTC or GMT. An abbreviation such as PST is refused, since
            /// it says a standard offset and not the clock a place keeps.
            static func zone(_ name: String) -> TimeZone? {
                guard name == "UTC" || name == "GMT" || name.contains("/") || TimeZone.knownTimeZoneIdentifiers.contains(name) else { return nil }
                return TimeZone(identifier: name)
            }

            /// What draws the clock, with the zone and the format fixed in it. `locale` says the am
            /// and pm and the figures. A view drawing it sets its environment's zone to `zone` too,
            /// since SwiftUI draws a style in the environment's zone, not the style's own.
            func style(locale: Locale) -> Date.VerbatimFormatStyle {
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = zone
                let format: Date.FormatString = switch self.format {
                case .hours24: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)"
                case .hours24Short: "\(hour: .defaultDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)"
                case .hours12: "\(hour: .defaultDigits(clock: .twelveHour, hourCycle: .oneBased)):\(minute: .twoDigits) \(dayPeriod: .standard(.abbreviated))"
                case .hours12Bare: "\(hour: .defaultDigits(clock: .twelveHour, hourCycle: .oneBased)):\(minute: .twoDigits)"
                }
                return Date.VerbatimFormatStyle(format: format, locale: locale, timeZone: zone, calendar: calendar)
            }

            /// What the clock draws at its widest, in the locale's own figures: a two-figure hour in
            /// the morning and in the afternoon, since am and pm draw at different widths. Laid
            /// hidden under the clock, in figures of one width, they are its room, since a text
            /// that keeps time by itself takes every point of width it is offered.
            func widest(locale: Locale) -> [String] {
                let style = style(locale: locale)
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = zone
                let day = DateComponents(calendar: calendar, timeZone: zone, year: 2027, month: 1, day: 4, minute: 0)
                let drawn = [10, 22].compactMap { hour -> String? in
                    var at = day
                    at.hour = hour
                    return at.date.map { style.format($0) }
                }
                // One of each: without a day period the two are the same drawing.
                return drawn.enumerated().filter { !drawn[..<$0.offset].contains($0.element) }.map(\.element)
            }
        }

        /// The name a step of the document's `timeline` changes this text by.
        var id: String?
        var marks = WidgetMarks()

        /// What `minutes` draws at `now`: the whole minutes left to `date`, rounded down, at most
        /// `furthest`'s, and once it has come `past`, or 0. Not the system's own timer format, which at a minute's
        /// precision draws "7 minutes" rather than a number and has no words for a time gone.
        func minutes(to date: Date, at now: Date) -> String {
            let left = date.timeIntervalSince(now)
            return left > 0 ? String(Int(min(left, Self.furthest) / 60)) : past ?? "0"
        }

        /// How long after a whole minute is left the next number is drawn: at the moment itself that
        /// minute is still whole, and an entry stands until the one after it. The date's own moment
        /// waits as long, so times whole minutes apart turn together, in one entry.
        static let instant: TimeInterval = 0.001
        /// The furthest a time is counted to, about thirty years: a `Date` past some thousands of
        /// centuries no longer tells its own minutes apart.
        static let furthest: TimeInterval = 1e9

        /// The moment after `now` from which `minutes` draws something else, or nil once `date` has
        /// come or while it is past `furthest`.
        static func nextMinute(to date: Date, after now: Date) -> Date? {
            let left = date.timeIntervalSince(now)
            guard left > 0, left < furthest else { return nil }
            return date - (left / 60).rounded(.down) * 60 + instant
        }
    }

    struct Glyph: Equatable, Sendable {
        var symbol: String
        var colour: WidgetColour?
        var size: Double = 17
        var id: String?
        var marks = WidgetMarks()
    }

    struct Image: Equatable, Sendable {
        /// The box it is drawn in, in points: a side given is fixed; one side alone keeps the
        /// picture's proportions; neither, and it takes the room it is given and gives it up first.
        var width: Double?, height: Double?
        enum Fit: String, CaseIterable, Sendable { case fill, fit }
        var name: String
        var fit: Fit = .fit
        var corner: Double = 0
        var marks = WidgetMarks()
    }

    struct Gauge: Equatable, Sendable {
        enum Style: String, CaseIterable, Sendable { case linear, circular, circularCapacity }
        var value: Double
        var min: Double = 0
        var max: Double = 1
        var label: String?
        var style: Style = .circular
        var colour: WidgetColour?
        var id: String?
        var marks = WidgetMarks()
    }

    struct Progress: Equatable, Sendable {
        var value: Double
        var colour: WidgetColour?
        /// A window of time the bar's caret marks how far through, drawn where the entry's moment
        /// falls in it: a usage bar's period, say, beside how much of it is spent.
        var mark: Mark?
        /// The bar's thickness in points, and the colour of the part not filled. With either, the
        /// bar is drawn in shapes, since the system's gauge takes neither.
        var thickness: Double?
        var track: WidgetColour?
        var id: String?
        var marks = WidgetMarks()

        struct Mark: Equatable, Sendable {
            var from: Date
            var to: Date

            /// How far through the window `now` is, held to 0 before it and 1 after.
            func fraction(at now: Date) -> Double {
                let span = to.timeIntervalSince(from)
                guard span > 0 else { return 1 }
                return min(max(now.timeIntervalSince(from) / span, 0), 1)
            }
        }
    }

    /// A line chart: series over a shared x, over a shaded band, with marked points and labelled
    /// axes. Every number is the document's own unit (an hour of the day, a degree).
    struct Chart: Equatable, Sendable {
        struct Point: Equatable, Sendable {
            var x: Double
            var y: Double
        }

        struct Series: Equatable, Sendable {
            /// In order of x, each x once.
            var points: [Point]
            var colour: WidgetColour?
            var width: Double = 2
            var dashed = false
        }

        struct Band: Equatable, Sendable {
            struct Span: Equatable, Sendable {
                var x: Double
                var low: Double
                var high: Double
            }
            /// In order of x, each x once.
            var spans: [Span]
            var colour: WidgetColour?
        }

        struct Marker: Equatable, Sendable {
            enum Side: String, CaseIterable, Sendable { case above, below }
            var at: Point
            var text: String?
            var side: Side = .above
            var colour: WidgetColour?
        }

        struct Axis: Equatable, Sendable {
            struct Label: Equatable, Sendable {
                var at: Double
                var text: String
            }
            /// The range drawn, which holds everything the chart draws. `min` is below `max`.
            var min: Double
            var max: Double
            var labels: [Label] = []
            /// A tick's length in points at each label, on the label's side of the plot; nil draws none.
            var ticks: Double?
            /// The `min` and `max` the document wrote and the axis took, as written, before a range
            /// too narrow is widened: the kept copy holds these and a step's points are drawn against
            /// them. An end not written, or written past a point and so the point's, is the points'
            /// own under the tree and under each step.
            var writtenMin: Double?
            var writtenMax: Double?

            /// The axis of a hidden chart: over its labels' span, or one either side of a lone
            /// label, or 0 to 1 with none, so nothing of the range the values set is drawn.
            var valueless: Axis {
                var axis = self
                let at = labels.map(\.at)
                switch (at.min(), at.max()) {
                case let (low?, high?) where high > low: (axis.min, axis.max) = (low, high)
                case let (low?, _): (axis.min, axis.max) = (low - 1, low + 1)
                default: (axis.min, axis.max) = (0, 1)
                }
                return axis
            }
        }

        var series: [Series] = []
        var band: Band?
        var markers: [Marker] = []
        var x = Axis(min: 0, max: 1)
        var y = Axis(min: 0, max: 1)
        /// The name a step of the document's `timeline` changes this chart by.
        var id: String?

        var marks = WidgetMarks()

        /// The chart with its axes and their labels and none of its values: no line, band or
        /// marker. What a private chart draws on a locked phone.
        var valueless: Chart {
            var chart = self
            chart.series = []
            chart.band = nil
            chart.markers = []
            // An axis's range is read from what the chart draws, so it is a value too: each is
            // drawn over its labels' own span, which the document wrote, and its labels and ticks
            // stand where they would whatever the values were.
            chart.x = chart.x.valueless
            chart.y = chart.y.valueless
            return chart
        }
    }

    /// A filled shape: a rule, a swatch, a bar, or with both sides given a badge's ground. A side
    /// given is fixed, and one not given takes the room there is.
    struct Shape: Equatable, Sendable {
        enum Form: String, CaseIterable, Sendable { case capsule, rectangle }
        var form: Form = .rectangle
        var colour: WidgetColour?
        var width: Double?
        var height: Double?
        /// A rectangle's alone: a capsule's ends are round already.
        var corner: Double = 0
        var id: String?
        var marks = WidgetMarks()
    }

    /// Topo himself, in one of the poses the engine draws for work, and idle.
    enum Pose: String, CaseIterable, Sendable {
        case idle, thinking, searching, building, writing, calendar
    }

    var kind: String {
        switch self {
        case .stack(let stack): stack.axis.rawValue
        case .text: "text"
        case .glyph: "glyph"
        case .image: "image"
        case .gauge: "gauge"
        case .progress: "progress"
        case .shape: "shape"
        case .chart: "chart"
        case .topo: "topo"
        case .spacer: "spacer"
        case .divider: "divider"
        case .control(let control): control.kind.rawValue
        }
    }

    var control: WidgetControl? { if case .control(let control) = self { control } else { nil } }

    /// The kinds a document may mark: what draws a value or holds what does. Topo, a spacer, a
    /// divider and a control draw none of the person's.
    static let markable: Set<String> = ["vstack", "hstack", "zstack", "text", "glyph", "image", "gauge", "progress", "shape", "chart"]

    /// This node's own marks, not those of the stacks it is in.
    var marks: WidgetMarks {
        switch self {
        case .stack(let each): each.marks
        case .text(let each): each.marks
        case .glyph(let each): each.marks
        case .image(let each): each.marks
        case .gauge(let each): each.marks
        case .progress(let each): each.marks
        case .shape(let each): each.marks
        case .chart(let each): each.marks
        case .topo, .spacer, .divider, .control: WidgetMarks()
        }
    }

    /// This node with `marks` as its own; a kind that takes none is returned as it is.
    func marked(_ marks: WidgetMarks) -> WidgetNode {
        switch self {
        case .stack(var each): each.marks = marks; return .stack(each)
        case .text(var each): each.marks = marks; return .text(each)
        case .glyph(var each): each.marks = marks; return .glyph(each)
        case .image(var each): each.marks = marks; return .image(each)
        case .gauge(var each): each.marks = marks; return .gauge(each)
        case .progress(var each): each.marks = marks; return .progress(each)
        case .shape(var each): each.marks = marks; return .shape(each)
        case .chart(var each): each.marks = marks; return .chart(each)
        case .topo, .spacer, .divider, .control: return self
        }
    }

    /// Every node of the tree with the marks it is drawn under: its own and every stack's above it.
    func walkMarked(_ inherited: WidgetMarks = WidgetMarks(), _ visit: (WidgetNode, WidgetMarks) -> Void) {
        let drawn = marks.under(inherited)
        visit(self, drawn)
        switch self {
        case .stack(let stack): stack.children.forEach { $0.walkMarked(drawn, visit) }
        case .control(let control): control.label.forEach { $0.walkMarked(drawn, visit) }
        default: break
        }
    }

    /// The fields a step of a document's `timeline` may set on a node of each kind, each replaced
    /// whole. Nothing that makes moments (a date, a mark) is here, so the caret's and the minutes'
    /// moments are the base tree's; nor a stack's children, an image or a control, whose tap is
    /// looked up by id in the document and so means one thing at every moment.
    static let settable: [String: [String]] = [
        "text": ["text", "colour"],
        "glyph": ["symbol", "colour"],
        "gauge": ["value", "min", "max", "label", "colour"],
        "progress": ["value", "colour"],
        "shape": ["colour", "width", "height"],
        "chart": ["series", "band", "markers", "x", "y"],
    ]

    /// The id a step changes this node by, for the kinds a step sets.
    var stepID: String? {
        switch self {
        case .text(let text): text.id
        case .glyph(let glyph): glyph.id
        case .gauge(let gauge): gauge.id
        case .progress(let progress): progress.id
        case .shape(let shape): shape.id
        case .chart(let chart): chart.id
        default: nil
        }
    }

    /// This node with `id` as its step id, where its kind takes one.
    func withStepID(_ id: String?) -> WidgetNode {
        switch self {
        case .text(var text): text.id = id; return .text(text)
        case .glyph(var glyph): glyph.id = id; return .glyph(glyph)
        case .gauge(var gauge): gauge.id = id; return .gauge(gauge)
        case .progress(var progress): progress.id = id; return .progress(progress)
        case .shape(var shape): shape.id = id; return .shape(shape)
        case .chart(var chart): chart.id = id; return .chart(chart)
        default: return self
        }
    }

    /// This tree with each node `nodes` names by its step id put in its place. A control's label
    /// is not looked into: a step changes no control.
    func replacing(_ nodes: [String: WidgetNode]) -> WidgetNode {
        if let id = stepID, let node = nodes[id] { return node }
        guard case .stack(var stack) = self else { return self }
        stack.children = stack.children.map { $0.replacing(nodes) }
        return .stack(stack)
    }

    /// Every node of the tree, this one first, then its children and a control's label in order.
    /// This tree as `accessoryInline` draws it, one glyph and one text on one line, and the kinds
    /// of what that drops.
    func inlined() -> (WidgetNode, dropped: [String]) {
        var text: WidgetNode?
        var glyph: WidgetNode?
        var dropped: [String] = []
        // The stacks are dropped, so what they marked is carried by the text and the glyph kept.
        walkMarked { each, marks in
            switch each {
            case .text where text == nil: text = each.marked(marks)
            case .glyph where glyph == nil: glyph = each.marked(marks)
            case .stack where each == self: break
            default: dropped.append(each.kind)
            }
        }
        return (.stack(.init(axis: .hstack, children: [glyph, text].compactMap { $0 })), dropped)
    }

    /// This tree with toggle `id` drawn `on`, in every family it is in.
    func settingOn(_ on: Bool, ofControl id: String) -> WidgetNode {
        switch self {
        case .stack(var stack):
            stack.children = stack.children.map { $0.settingOn(on, ofControl: id) }
            return .stack(stack)
        case .control(var control) where control.id == id && control.kind == .toggle:
            control.on = on
            return .control(control)
        default:
            return self
        }
    }

    /// This tree with every text, a control's label's included, cut to `limit` characters.
    func cuttingTexts(to limit: Int) -> WidgetNode {
        switch self {
        case .stack(var stack):
            stack.children = stack.children.map { $0.cuttingTexts(to: limit) }
            return .stack(stack)
        case .text(var text):
            text.text = String(text.text.prefix(limit))
            text.past = text.past.map { String($0.prefix(limit)) }
            return .text(text)
        case .control(var control):
            control.label = control.label.map { $0.cuttingTexts(to: limit) }
            return .control(control)
        default:
            return self
        }
    }

    /// This tree with every control taken out, and each stack that leaves empty: nil when nothing is left.
    var withoutControls: WidgetNode? {
        switch self {
        case .control: return nil
        case .stack(var stack) where !stack.children.isEmpty:
            stack.children = stack.children.compactMap(\.withoutControls)
            return stack.children.isEmpty ? nil : .stack(stack)
        default: return self
        }
    }

    func walk(_ visit: (WidgetNode) -> Void) {
        visit(self)
        switch self {
        case .stack(let stack): stack.children.forEach { $0.walk(visit) }
        case .control(let control): control.label.forEach { $0.walk(visit) }
        default: break
        }
    }
}

// MARK: The accented group

extension WidgetMarks {
    /// The tokens that carry no meaning of their own: words, rules and grounds.
    static let neutral: Set<WidgetColour.Token> = [.text, .textMuted, .border, .background, .surface, .clear]

    /// Whether `node`, drawn under `inherited`, is in the accented group: its own mark or a stack's
    /// above it. What `WidgetNodeView` hands `widgetAccentable` is the node's own mark, which the
    /// system carries to everything under it, so the two agree.
    static func accented(_ node: WidgetNode, under inherited: WidgetMarks) -> Bool {
        node.marks.under(inherited).accent
    }

    /// The colours that are not neutral in the tree that share an opacity with another, by the group
    /// they are drawn in: an accented watch face draws a group in one colour and tells its views apart
    /// by opacity alone, so only those read the same. A tinted or clear Home Screen draws both groups
    /// in one colour, so `asOne` counts every node in the rest, marked or not. A colour left to its default is the default's
    /// (the highlight for a gauge, a bar, a shape and a line). A hex is compared as the channels it
    /// is drawn in, however it is spelt, and in each appearance apart, so a light/dark pair counts by
    /// both halves; one drawn at no opacity is not drawn, and is left out.
    /// Every tree in `trees` counts together, so a colour one moment draws and another moment's
    /// colour are compared too.
    static func colourGroups(_ trees: [WidgetNode], asOne: Bool) -> (accented: Set<String>, rest: Set<String>) {
        /// What is drawn alike but for its colour: one appearance, one opacity.
        struct Look: Hashable { var dark: Bool, opacity: Int }
        func byte(_ channel: Double) -> Int { Int((channel * 255).rounded()) }
        var accented: [Look: Set<String>] = [:], rest: [Look: Set<String>] = [:]
        for tree in trees { tree.walkMarked { node, marks in
            let highlight = WidgetColour.token(.highlight)
            var colours: [WidgetColour] = []
            switch node {
            case .text(let text): colours = text.colour.map { [$0] } ?? []
            case .glyph(let glyph): colours = glyph.colour.map { [$0] } ?? []
            case .gauge(let gauge): colours = [gauge.colour ?? highlight]
            case .progress(let progress): colours = [progress.colour ?? highlight] + (progress.track.map { [$0] } ?? [])
            case .shape(let shape): colours = [shape.colour ?? highlight]
            case .chart(let chart):
                colours = chart.series.map { $0.colour ?? highlight } + chart.markers.compactMap(\.colour)
                    + (chart.band?.colour.map { [$0] } ?? [])
            default: break
            }
            for colour in colours {
                for dark in [false, true] {
                    let (name, opacity): (String, Int)
                    switch colour {
                    case .token(let token):
                        if neutral.contains(token) { continue }
                        (name, opacity) = (token.rawValue, 255)
                    case .hex(let light, let night):
                        guard let drawn = Theme.Channels(dark ? night : light), byte(drawn.alpha) > 0 else { continue }
                        opacity = byte(drawn.alpha)
                        name = String(format: "#%02X%02X%02X", byte(drawn.red), byte(drawn.green), byte(drawn.blue))
                            + (opacity == 255 ? "" : String(format: "%02X", opacity))
                    }
                    let look = Look(dark: dark, opacity: opacity)
                    if marks.accent, !asOne { accented[look, default: []].insert(name) } else { rest[look, default: []].insert(name) }
                }
            }
        } }
        func alike(_ byLook: [Look: Set<String>]) -> Set<String> {
            byLook.values.filter { $0.count > 1 }.reduce(into: []) { $0.formUnion($1) }
        }
        return (alike(accented), alike(rest))
    }
}

// MARK: Writing back

extension WidgetDocument {
    /// The document as JSON, which is what the app keeps: what was read, and nothing refused, so
    /// the extension's read of the kept copy is a read with no notes.
    var json: [String: Any] {
        var object: [String: Any] = ["version": Self.version, "revision": revision]
        var trees: [String: Any] = [:]
        for (family, node) in families { trees[family.rawValue] = node.json }
        object["families"] = trees
        if let tint { object["tint"] = tint.json }
        if let until { object["until"] = WidgetReader.dates.string(from: until) }
        if let tap { object["tap"] = tap.json }
        if let relevance { object["relevance"] = relevance }
        if !relevant.isEmpty { object["relevant"] = relevant.map(\.json) }
        if let poll { object["poll"] = ["url": poll.url, "every": poll.every] }
        if !steps.isEmpty {
            object["timeline"] = steps.map { step -> [String: Any] in
                var written: [String: Any] = ["at": WidgetReader.fractionalDates.string(from: step.at)]
                if let relevance = step.relevance { written["relevance"] = relevance }
                written["set"] = (try? JSONSerialization.jsonObject(with: Data(step.set.utf8))) ?? [String: Any]()
                return written
            }
        }
        return object
    }

    var text: String {
        let data = (try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}

extension WidgetNode {
    var json: [String: Any] {
        var object: [String: Any] = ["kind": kind]
        switch self {
        case .stack(let stack):
            object["children"] = stack.children.map(\.json)
            if let spacing = stack.spacing { object["spacing"] = spacing }
            object["alignment"] = stack.alignment
        case .text(let text):
            object["text"] = text.text
            object["style"] = text.style.rawValue
            if let weight = text.weight { object["weight"] = weight.rawValue }
            object["design"] = text.design.rawValue
            if let colour = text.colour { object["colour"] = colour.json }
            if let lines = text.lines { object["lines"] = lines }
            if let clock = text.clock {
                object["clock"] = clock.zone.identifier
                object["format"] = clock.format.rawValue
            }
            if let date = text.date {
                object["date"] = WidgetReader.dates.string(from: date)
                object["dateStyle"] = text.dateStyle.rawValue
                if let past = text.past { object["past"] = past }
            }
        case .glyph(let glyph):
            object["symbol"] = glyph.symbol
            if let colour = glyph.colour { object["colour"] = colour.json }
            object["size"] = glyph.size
        case .image(let image):
            object["name"] = image.name
            object["fit"] = image.fit.rawValue
            object["corner"] = image.corner
            if let width = image.width { object["width"] = width }
            if let height = image.height { object["height"] = height }
        case .gauge(let gauge):
            object["value"] = gauge.value
            object["min"] = gauge.min
            object["max"] = gauge.max
            if let label = gauge.label { object["label"] = label }
            object["style"] = gauge.style.rawValue
            if let colour = gauge.colour { object["colour"] = colour.json }
        case .progress(let progress):
            object["value"] = progress.value
            if let colour = progress.colour { object["colour"] = colour.json }
            if let mark = progress.mark {
                // To the millisecond: a window under a second wide is one the reader takes, and
                // whole seconds would write it back with its ends equal, which it refuses.
                object["mark"] = ["from": WidgetReader.fractionalDates.string(from: mark.from),
                                  "to": WidgetReader.fractionalDates.string(from: mark.to)]
            }
            if let thickness = progress.thickness { object["thickness"] = thickness }
            if let track = progress.track { object["track"] = track.json }
        case .shape(let shape):
            object["shape"] = shape.form.rawValue
            if let colour = shape.colour { object["colour"] = colour.json }
            if let width = shape.width { object["width"] = width }
            if let height = shape.height { object["height"] = height }
            if shape.form == .rectangle { object["corner"] = shape.corner }
        case .chart(let chart):
            object.merge(chart.json) { $1 }
        case .topo(let pose):
            object["pose"] = pose.rawValue
        case .spacer(let min):
            object["min"] = min
        case .divider:
            break
        case .control(let control):
            object["id"] = control.id
            object["label"] = control.label.map(\.json)
            object["action"] = control.action.json
            if control.kind == .toggle { object["on"] = control.on }
            if control.unlock { object["unlock"] = true }
        }
        if marks.private { object["private"] = true }
        if marks.accent { object["accent"] = true }
        if let id = stepID { object["id"] = id }
        return object
    }
}

extension WidgetNode.Chart {
    var json: [String: Any] {
        func axis(_ axis: Axis) -> [String: Any] {
            var object: [String: Any] = ["labels": axis.labels.map { ["at": $0.at, "text": $0.text] as [String: Any] }]
            if let low = axis.writtenMin { object["min"] = low }
            if let high = axis.writtenMax { object["max"] = high }
            if let ticks = axis.ticks { object["ticks"] = ticks }
            return object
        }
        var object: [String: Any] = ["x": axis(x), "y": axis(y)]
        object["series"] = series.map { series in
            var each: [String: Any] = ["points": series.points.map { [$0.x, $0.y] }, "width": series.width, "dashed": series.dashed]
            if let colour = series.colour { each["colour"] = colour.json }
            return each
        }
        if let band {
            var each: [String: Any] = ["points": band.spans.map { [$0.x, $0.low, $0.high] }]
            if let colour = band.colour { each["colour"] = colour.json }
            object["band"] = each
        }
        object["markers"] = markers.map { marker in
            var each: [String: Any] = ["x": marker.at.x, "y": marker.at.y, "side": marker.side.rawValue]
            if let text = marker.text { each["text"] = text }
            if let colour = marker.colour { each["colour"] = colour.json }
            return each
        }
        return object
    }
}

// MARK: The archive

/// What a family's timeline costs WidgetKit, judged where the document is read. WidgetKit archives
/// every entry's view, in light and in dark, and each image the tree draws once, at the bytes of
/// the PNG kept; chronod refuses a timeline whose archive passes `ceiling` (`reload: failed with
/// too large timeline archive <bytes>`, `CHSErrorDomain` 1050) and the widget draws its blank
/// placeholder, with nothing logged by Topo (#1015, #1019). The costs below are an entry's bytes
/// for each kind of node, measured on the iOS 27.3 simulator's own WidgetKit and taken at or above
/// every measurement (`docs/widgets.md`, *The archive*); the phone archives heavier, since it
/// refused every time a document the simulator archives at 6.3 MB, so a view is counted at
/// `phoneFactor` times what the simulator measured.
enum WidgetArchive {
    /// chronod's ceiling, bracketed on the iOS 27.3 simulator: 10,338,952 bytes archived and
    /// 10,741,544 were refused.
    static let ceiling = 10 * 1024 * 1024
    /// What a family's estimate is held to, a megabyte under the ceiling.
    static let budget = 9 * 1024 * 1024
    /// What a slot's kept PNGs may come to together (`topo widget image`). A tree that draws any
    /// image keeps this much of `budget` for them, whichever images they are.
    static let imageBudget = 3 * 1024 * 1024
    /// The most entries one timeline holds (`SurfaceProvider.timeline`). A tree with a `mark` or a
    /// text counted in `minutes` is counted at this many; any other at one, and one more for each of its steps.
    static let entryLimit = 32
    static let phoneFactor = 2

    /// An entry's own bytes, whatever it draws.
    static let entry = 4_500
    static let stack = 300
    static let control = 2_500

    /// The bytes one entry's drawing of `node` adds, its children and a control's label apart. A
    /// line's first ten points cost the most (a ten-point line measured nearly what a hundred did);
    /// a gauge is the heaviest node short of a chart.
    static func cost(_ node: WidgetNode) -> Int {
        switch node {
        case .stack: stack
        case .control: control
        case .text(let text): 900 + 4 * (text.text.count + (text.past?.count ?? 0))
        case .glyph: 500
        case .image: 1_000
        case .gauge: 4_500
        case .progress: 700
        case .shape, .spacer, .divider: 300
        case .topo: 400
        case .chart(let chart):
            7_000 + chart.series.reduce(0) { $0 + line($1.points.count, first: 450, then: 110) }
                + (chart.band.map { line($0.spans.count, first: 120, then: 30) } ?? 0)
                + 600 * (chart.markers.count + chart.x.labels.count + chart.y.labels.count)
        }
    }

    private static func line(_ points: Int, first: Int, then: Int) -> Int {
        1_000 + first * min(points, 10) + then * max(points - 10, 0)
    }

    /// The entries a tree's timeline is counted at.
    static func entries(_ tree: WidgetNode) -> Int {
        var timed = false
        tree.walk { node in
            switch node {
            case .progress(let progress) where progress.mark != nil: timed = true
            case .text(let text) where text.dateStyle == .minutes && text.date != nil: timed = true
            default: break
            }
        }
        return timed ? entryLimit : 1
    }

    /// The archive a tree is estimated at: its views at every entry, and its images' share.
    static func estimate(_ tree: WidgetNode) -> Int {
        var bytes = entry
        var images = false
        tree.walk { node in
            bytes += cost(node)
            if case .image = node { images = true }
        }
        return phoneFactor * entries(tree) * bytes + (images ? imageBudget : 0)
    }

    /// The bytes an entry's nodes may come to in a tree counted at `entries` that does or does
    /// not draw an image, so that `estimate` stays within `budget`.
    static func room(entries: Int, images: Bool) -> Int {
        (budget - (images ? imageBudget : 0)) / (phoneFactor * entries) - entry
    }

    static func megabytes(_ bytes: Int) -> String {
        String(format: "%.1f MB", Double(bytes) / Double(1024 * 1024))
    }
}

// MARK: The reader

/// One read of one document: the notes and the counts it gathers as it walks.
final class WidgetReader {
    private(set) var notes: [String] = []
    /// What the document draws as written but would draw better otherwise (`Reading.advice`).
    private(set) var advice: [String] = []
    /// Nodes kept across the whole document, which the node budget is held against.
    private(set) var nodes = 0
    private let source: WidgetDocument.Source
    private var family: WidgetFamilyName = .default
    private var controls = 0
    private var images = 0
    /// The bytes an entry of the family being read has come to (`WidgetArchive.cost`), what they
    /// may come to, and what that room was reckoned on: the entries the family is counted at and
    /// whether it draws an image, both read from the tree as written, before anything is cut.
    private var weight = 0
    private var room = Int.max
    private var entries = 1
    private var imaged = false
    /// Whether `entries` counts the steps that name the tree's nodes rather than a mark or minutes.
    private var stepCounted = false
    /// Every control id kept, with its action, so an id reused in another family names the same
    /// control and nothing else.
    private var ids: [String: WidgetControl] = [:]
    private var idsInFamily: Set<String> = []
    /// Every node's step id kept, with its kind, so an id names nodes of one kind in every family.
    private var nodeKinds: [String: String] = [:]
    /// The `timeline`'s steps as written and judged so far, in order of `at`: each node a step
    /// names is read with it, as the node is.
    private var pending: [PendingStep] = []

    private struct PendingStep {
        /// Where the step stands in the list as written, which its notes name.
        let index: Int
        let at: Date
        /// The fields as written, by id.
        let set: [String: [String: Any]]
        /// How relevant the document is from `at` on, where the step says.
        let relevance: Double?
        /// Whether it scores, or names a node of the families as written with a field a step sets on
        /// that node's kind, so it takes a place in the spacing and the limit; one that does not is
        /// read only to be told why it sets nothing.
        let counts: Bool
        /// The settable fields as written, by id, for each id a family's node took.
        var kept: [String: [String: Any]] = [:]
        var nodes: [WidgetFamilyName: [String: WidgetNode]] = [:]
    }
    /// Reading a Live Activity's region (`ActivityDocument`): the lock screen's text budget, and
    /// no image, since it has no slot of images.
    private var activity = false
    /// Whether that region holds buttons (`ActivityRegion.takesButtons`). It holds no toggle, whose
    /// state only an update could draw, and no link, which ActivityKit follows in the expanded
    /// island alone.
    private var takesButtons = false
    /// Reading a document a slot's poll fetched (`WidgetDocument.read(_:from:polled:)`).
    var polled = false

    init(source: WidgetDocument.Source) {
        self.source = source
    }

    /// One tree for a Live Activity's region, read with the lock screen's budget: it shows on a
    /// locked phone whichever region it is. An image in it is refused with a note, and so is a
    /// control, but for a button in a region that holds them.
    func region(_ tree: [String: Any], _ path: String, buttons: Bool) -> WidgetNode? {
        activity = true
        takesButtons = buttons
        family = .accessoryRectangular
        controls = 0
        // A Live Activity has no timeline to archive.
        room = Int.max
        idsInFamily = []
        return node(tree, path, depth: 1)
    }

    nonisolated(unsafe) static let dates: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()
    nonisolated(unsafe) static let fractionalDates: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    func note(_ path: String, _ why: String) { notes.append("\(path) \(why)") }
    /// Another reader's notes, taken as this one's (a tracker's, read inside an activity).
    func append(notes more: [String]) { notes += more }

    /// The entries a tree as written is counted at: `WidgetArchive.entryLimit` for a `mark` or a
    /// text counted in `minutes`, and otherwise one and one more for each of `steps` (the ids each
    /// step of the timeline names) that names a node of the tree and each of the `scored` steps,
    /// which are entries of every family's, up to that limit; whether it
    /// draws an image; and whether its steps are what it is counted at. Read before the tree is, so
    /// what is cut for the archive is cut against the most the tree could ask for.
    static func timeline(_ tree: [String: Any], steps: [Set<String>] = [], scored: Int = 0) -> (entries: Int, images: Bool, steps: Bool) {
        var timed = false, images = false
        var named: Set<String> = []
        func scan(_ object: [String: Any]) {
            if let id = object["id"] as? String, object["kind"] as? String != nil { named.insert(id) }
            switch object["kind"] as? String {
            case "progress" where object["mark"] != nil: timed = true
            case "text" where object["dateStyle"] as? String == "minutes" && object["date"] != nil: timed = true
            case "image": images = true
            default: break
            }
            // A control's label may be one node rather than a list of them, as the reader takes it.
            for key in ["children", "label"] {
                let held = object[key].map { ($0 as? [Any]) ?? [$0] } ?? []
                for child in held { if let child = child as? [String: Any] { scan(child) } }
            }
        }
        scan(tree)
        // A step that names a node of the tree is an entry of its own, and so is one that scores.
        let stepped = scored + steps.filter { !$0.isDisjoint(with: named) }.count
        return (timed ? WidgetArchive.entryLimit : min(WidgetArchive.entryLimit, 1 + stepped), images, !timed && stepped > 0)
    }

    /// Takes `bytes` of an entry against the family's archive, or says why the node at `path` is
    /// cut: with it, the family's timeline is estimated past `WidgetArchive.budget`.
    private func charge(_ bytes: Int, _ path: String) -> Bool {
        guard weight + bytes > room else {
            weight += bytes
            return true
        }
        let estimate = WidgetArchive.phoneFactor * entries * (WidgetArchive.entry + weight + bytes) + (imaged ? WidgetArchive.imageBudget : 0)
        let counted = entries == 1 ? "one entry" : "\(entries) entries, for its \(stepCounted ? "steps" : "mark or minutes"),"
        let images = imaged ? " with \(WidgetArchive.megabytes(WidgetArchive.imageBudget)) kept for its images" : ""
        let fewer = entries == 1 ? "" : stepCounted ? ", or fewer steps" : ", or no mark and no minutes"
        note(path, "is cut: with it this family's timeline would archive at about \(WidgetArchive.megabytes(estimate)) (\(counted) drawn in light and dark\(images)), past the \(WidgetArchive.megabytes(WidgetArchive.budget)) a widget is held to, and WidgetKit draws a widget past \(WidgetArchive.megabytes(WidgetArchive.ceiling)) as a blank box; fewer gauges, chart points or words fit\(fewer)")
        return false
    }

    // MARK: The top level

    func document(_ root: [String: Any]) -> WidgetDocument {
        var document = WidgetDocument()
        let known: Set<String> = ["version", "revision", "families", "tint", "until", "tap", "relevance", "relevant", "poll", "timeline"]
        for key in root.keys.sorted() where !known.contains(key) { note(key, "is not a field of a widget") }
        if polled {
            // The slot's own, the set document's: a tap is judged against its controls and its
            // revision, and its timeline ends at its `until`.
            for key in ["tap", "until", "relevant", "poll"] where root[key] != nil {
                note(key, "is the slot's own, kept from the document set on it, and was not read")
            }
            if root["timeline"] != nil { note("timeline", "is not read in a polled document, which draws no steps of its own") }
        }
        if let revision = root["revision"] {
            switch source {
            case .mind: note("revision", "is the app's to write, and was not read")
            case .store:
                if let number = integer(revision), number >= 0 { document.revision = number }
                else { note("revision", "is not a whole number") }
            }
        }
        if let tint = root["tint"] {
            if let colour = WidgetColour(tint) { document.tint = colour } else { note("tint", Self.notAColour) }
        }
        if !polled, let until = root["until"] {
            if let date = date(until) { document.until = date } else { note("until", Self.notADate) }
        }
        if !polled, let tap = root["tap"] {
            // The whole widget's tap is a URL the system hands Topo, which carries no intent: a
            // turn's and a URL's name the slot, and the app reads the rest from its document.
            document.tap = action(tap, "tap", allowing: ["turn", "open", "url"])
        }
        if let relevance = root["relevance"] {
            if let number = finite(relevance), (0...1).contains(number) { document.relevance = number }
            else { note("relevance", "is not a number between 0 and 1") }
        }
        if !polled, let relevant = root["relevant"] { document.relevant = self.relevant(relevant) }
        if !polled, let poll = root["poll"] { document.poll = self.poll(poll) }
        // Before the trees, so each node a step names is read with its steps.
        if !polled, let timeline = root["timeline"] { pending = steps(timeline, until: document.until, targets: Self.targets(root["families"])) }
        guard let trees = root["families"] else { note("families", "is missing"); return document }
        guard let object = trees as? [String: Any] else { note("families", "is not an object"); return document }
        // The default first, so a family written after it counts against the same budget in a
        // fixed order however the object was written.
        let order = WidgetFamilyName.allCases.filter { object[$0.rawValue] != nil }
        for key in object.keys.sorted() where WidgetFamilyName(rawValue: key) == nil {
            note("families.\(key)", "is not a family; the families are \(WidgetFamilyName.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        for family in order.sorted(by: { $0 == .default && $1 != .default }) {
            self.family = family
            controls = 0
            idsInFamily = []
            let path = "families.\(family.rawValue)"
            guard let tree = object[family.rawValue] as? [String: Any] else {
                note(path, "is not a node")
                continue
            }
            (entries, imaged, stepCounted) = Self.timeline(tree, steps: pending.filter { $0.counts && $0.relevance == nil }.map { Set($0.set.keys) },
                                                             scored: pending.filter { $0.relevance != nil }.count)
            weight = 0
            room = WidgetArchive.room(entries: entries, images: imaged)
            guard var node = self.node(tree, path, depth: 1) else { continue }
            if family == .accessoryInline { node = inline(node, path) }
            document.families[family] = node
        }
        // `default` is read with the home screen's limit and cut to the lock screen's where it
        // draws there, which is said here since the cut is made at the draw.
        let lockScreen = WidgetFamilyName.allCases.filter { $0.isAccessory && $0 != .accessoryCorner }
        if source == .mind, let fallback = document.families[.default], let missing = lockScreen.first(where: { document.families[$0] == nil }) {
            var longest = 0
            fallback.walk { if case .text(let text) = $0 { longest = max(longest, text.text.count, text.past?.count ?? 0) } }
            // A step's words are cut there too.
            for step in pending {
                for case .text(let text) in (step.nodes[.default] ?? [:]).values { longest = max(longest, text.text.count) }
            }
            if longest > WidgetDocument.accessoryTextLimit {
                note("families.default", "has a text of \(longest) characters, and draws on \(missing.rawValue), a lock-screen family, cut to \(WidgetDocument.accessoryTextLimit)")
            }
        }
        // A home-screen family is drawn redacted only where the system draws it under the privacy
        // reason, by the person's settings: a mark there is kept and said, not refused.
        if source == .mind {
            for family in drawnOnHomeScreen(document) {
                var marked = false
                document.families[family]?.walk { if $0.marks.private { marked = true } }
                if marked {
                    advice.append("families.\(family.rawValue) marks a value private, and draws on the Home Screen, where it is redacted only where the system draws that family locked, by the person's settings")
                }
            }
        }
        document.steps = keptSteps()
        // An accented watch face draws each group in one colour, and a tinted or clear Home Screen
        // both in one, so two colours there that say different things read the same: in the tree as
        // written, or as any step of the timeline draws it.
        if source == .mind {
            let drawnOnHome = drawnOnHomeScreen(document)
            for family in WidgetFamilyName.allCases {
                guard let tree = document.families[family] else { continue }
                let moments = document.steps.filter { !($0.nodes[family] ?? [:]).isEmpty }.compactMap { document.tree(for: family, at: $0.at) }
                let home = drawnOnHome.contains(family)
                let groups = WidgetMarks.colourGroups([tree] + moments, asOne: home)
                for (accented, colours) in [(true, groups.accented), (false, groups.rest)] where colours.count > 1 {
                    let alike = home ? ", which a tinted or clear Home Screen draws as one colour, marked accent or not"
                        : " in \(accented ? "its accented nodes" : "what it does not mark accent"), which an accented watch face draws as one colour"
                    let instead = home ? "or give one side less opacity (#RRGGBBAA)" : "or mark one side \"accent\""
                    advice.append("families.\(family.rawValue) draws \(colours.sorted().joined(separator: ", "))\(alike): say the state in words or a glyph, \(instead)")
                }
            }
        }
        // `accessoryInline` draws the default as one line (`tree(for:)`), which is said here.
        if source == .mind, let fallback = document.families[.default], document.families[.accessoryInline] == nil {
            _ = inline(fallback, "families.default, on accessoryInline,")
        }
        return document
    }

    /// The families whose trees a Home Screen draws: its own, and `default` where the document
    /// leaves one of an iPhone's out. The extra large left out is not counted: it is an iPad's, and
    /// few documents write it, so the advice would be said of nearly every `default`.
    private func drawnOnHomeScreen(_ document: WidgetDocument) -> [WidgetFamilyName] {
        let left = WidgetFamilyName.homeScreen.contains { $0 != .systemExtraLarge && document.families[$0] == nil }
        return WidgetFamilyName.homeScreen + (left ? [.default] : [])
    }

    /// A slot's `poll`, `{"url": "https://…", "every": minutes}`: a URL `WidgetPoll.refusal`
    /// refuses polls nothing, with a note, and the rest of the document stands; `every` is
    /// `WidgetPoll.everyDefault` where it is missing, and outside `WidgetPoll.minutes` is the bound.
    func poll(_ raw: Any, _ path: String = "poll") -> WidgetPoll? {
        let shape = "{\"url\": \"https://…\", \"every\": minutes}"
        guard let object = raw as? [String: Any] else {
            note(path, "is not a poll: \(shape), and the slot polls nothing")
            return nil
        }
        for key in object.keys.sorted() where !["url", "every"].contains(key) { note("\(path).\(key)", "is not a field of a poll") }
        guard let url = object["url"] as? String else {
            note("\(path).url", "is missing or not a string, and the slot polls nothing")
            return nil
        }
        if let why = WidgetPoll.refusal(url) {
            note("\(path).url", why + ", and the slot polls nothing")
            return nil
        }
        var every = WidgetPoll.everyDefault
        if let raw = object["every"] {
            let range = WidgetPoll.minutes
            if let minutes = integer(raw) {
                every = min(max(minutes, range.lowerBound), range.upperBound)
                if every != minutes {
                    note("\(path).every", "is \(minutes) minutes, outside \(range.lowerBound) to \(range.upperBound), and is \(every)")
                }
            } else {
                note("\(path).every", "is not a whole number of minutes, and is \(every)")
            }
        }
        return WidgetPoll(url: url, every: every)
    }

    /// `relevant`: at most `relevantLimit` contexts, each read on its own, so one that lies is
    /// dropped with a note and the rest stand.
    private func relevant(_ raw: Any) -> [WidgetRelevant] {
        guard let list = raw as? [Any] else {
            note("relevant", "is not a list of contexts")
            return []
        }
        if list.count > WidgetDocument.relevantLimit {
            note("relevant", "has \(list.count) contexts, and a slot takes \(WidgetDocument.relevantLimit); the rest were dropped")
        }
        return list.prefix(WidgetDocument.relevantLimit).enumerated().compactMap { index, item in
            context(item, "relevant.\(index)")
        }
    }

    private static let contexts = "{\"from\", \"to\"}, {\"place\": …}, {\"near\": …}, {\"sleep\": …} or {\"headphones\": true}"

    private func context(_ raw: Any, _ path: String) -> WidgetRelevant? {
        func drop(_ why: String) -> WidgetRelevant? { note(path, why + ", and was dropped"); return nil }
        guard let object = raw as? [String: Any] else { return drop("is not a context: one of \(Self.contexts)") }
        let keys = Set(object.keys)
        if keys == ["from", "to"] {
            guard let from = object["from"].flatMap(date), let to = object["to"].flatMap(date) else {
                return drop("has a from or to that \(Self.notADate)")
            }
            guard to > from else { return drop("ends at or before it starts") }
            return .dates(from: from, to: to)
        }
        guard keys.count == 1, let key = keys.first else { return drop("is not a context: one of \(Self.contexts)") }
        let value = object[key]!
        switch key {
        case "place":
            guard let name = value as? String, let place = WidgetRelevant.Place(rawValue: name) else {
                return drop("is not a place: \(WidgetRelevant.Place.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            return .place(place)
        case "sleep":
            guard let name = value as? String, let sleep = WidgetRelevant.Sleep(rawValue: name) else {
                return drop("is not a sleep: \(WidgetRelevant.Sleep.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            return .sleep(sleep)
        case "headphones":
            guard let on = value as? NSNumber, CFGetTypeID(on) == CFBooleanGetTypeID(), on.boolValue else {
                return drop("is only ever true")
            }
            return .headphones
        case "near":
            guard let near = value as? [String: Any], Set(near.keys) == ["lat", "lon", "radius"],
                  let latitude = near["lat"].flatMap(finite), let longitude = near["lon"].flatMap(finite),
                  let radius = near["radius"].flatMap(finite) else {
                return drop("is not {\"lat\", \"lon\", \"radius\"} in numbers")
            }
            guard (-90...90).contains(latitude), (-180...180).contains(longitude) else {
                return drop("is not a place on the Earth")
            }
            guard WidgetRelevant.radii.contains(radius) else {
                return drop("has a radius outside \(Int(WidgetRelevant.radii.lowerBound))–\(Int(WidgetRelevant.radii.upperBound)) m")
            }
            return .near(latitude: latitude, longitude: longitude, radius: radius)
        default:
            return drop("is not a context: one of \(Self.contexts)")
        }
    }

    /// `accessoryInline` draws one line: one text and one glyph, and nothing else.
    private func inline(_ node: WidgetNode, _ path: String) -> WidgetNode {
        let (line, dropped) = node.inlined()
        if !dropped.isEmpty {
            note(path, "draws one text and one glyph on one line, so its \(dropped.joined(separator: ", ")) were dropped")
        }
        return line
    }

    // MARK: The timeline

    /// The fields a step may set on each node id of the families as written, by the kinds of the
    /// nodes that carry it, so a step that names none of them and scores nothing takes no other step's place: each
    /// node of a kind a step sets, reached through stacks no deeper than `depthLimit`, as the
    /// reader walks the tree. A control's label is not walked, since no step changes it. A node
    /// counted here may still be refused as it is read (an id another node or control has, past
    /// the node budget, cut for the archive), and its step keeps the place it took.
    static func targets(_ families: Any?) -> [String: Set<String>] {
        var targets: [String: Set<String>] = [:]
        func scan(_ object: [String: Any], depth: Int) {
            guard depth <= WidgetDocument.depthLimit, let kind = object["kind"] as? String else { return }
            if let id = object["id"] as? String, let allowed = WidgetNode.settable[kind] { targets[id, default: []].formUnion(allowed) }
            guard ["vstack", "hstack", "zstack"].contains(kind) else { return }
            for child in (object["children"] as? [Any]) ?? [] { if let child = child as? [String: Any] { scan(child, depth: depth + 1) } }
        }
        for (key, tree) in (families as? [String: Any]) ?? [:] where WidgetFamilyName(rawValue: key) != nil {
            if let tree = tree as? [String: Any] { scan(tree, depth: 1) }
        }
        return targets
    }

    /// `timeline`'s steps, each read on its own so one that lies is dropped with a note and the
    /// rest stand: an `at` with a `set` of fields by id, a `relevance` or both, before `until`, at least
    /// `WidgetDocument.stepSpacing` after the step read before it, and at most
    /// `WidgetDocument.stepLimit` of them. Only a step that scores, or names one of `targets` with a field it
    /// may set there, is spaced and counted, so a step that does neither on the tree as written
    /// costs no other its place.
    /// What each id's fields are worth is judged with the node it names (`stepped`).
    private func steps(_ raw: Any, until: Date?, targets: [String: Set<String>]) -> [PendingStep] {
        guard let list = raw as? [Any] else {
            note("timeline", "is not a list of steps, and was not read")
            return []
        }
        var read: [PendingStep] = []
        for (index, item) in list.enumerated() {
            let path = "timeline[\(index)]"
            guard let object = item as? [String: Any] else { note(path, "is not a step {\"at\": …, \"set\": {…}}, and was dropped"); continue }
            for key in object.keys.sorted() where !["at", "set", "relevance"].contains(key) { note("\(path).\(key)", "is not a field of a step") }
            guard let at = object["at"].flatMap(date) else { note("\(path).at", Self.notADate + ", and the step was dropped"); continue }
            // `until` is kept to the second, so a step is judged against it as the kept copy is.
            if let until, at >= Date(timeIntervalSince1970: until.timeIntervalSince1970.rounded(.down)) {
                note("\(path).at", "is at or past until, when the slot draws the default, so the step would never draw and was dropped")
                continue
            }
            var relevance: Double?
            if let raw = object["relevance"] {
                if let number = finite(raw), (0...1).contains(number) { relevance = number }
                else { note("\(path).relevance", "is not a number between 0 and 1") }
            }
            // A step that scores needs no `set`, and keeps its score where its `set` is refused.
            let fields = object["set"] as? [String: Any]
            if fields == nil, object["set"] != nil || relevance == nil {
                note("\(path).set", "is not an object of fields by node id, and " + (relevance == nil ? "the step was dropped" : "was not read"))
                if relevance == nil { continue }
            }
            var set: [String: [String: Any]] = [:]
            for (id, value) in (fields ?? [:]).sorted(by: { $0.key < $1.key }) {
                guard WidgetDocument.isName(id) else { note("\(path).set.\(id)", "is not a node id ([a-z0-9-], 1 to 32 characters), and was not read"); continue }
                guard let patch = value as? [String: Any] else { note("\(path).set.\(id)", "is not an object of fields, and was not read"); continue }
                set[id] = patch
            }
            guard !set.isEmpty || relevance != nil else { note("\(path).set", "sets nothing, and the step was dropped"); continue }
            let counts = relevance != nil || set.contains { id, patch in !(targets[id] ?? []).isDisjoint(with: patch.keys) }
            read.append(PendingStep(index: index, at: at, set: set, relevance: relevance, counts: counts))
        }
        var kept: [PendingStep] = [], counted: [PendingStep] = []
        for step in read.sorted(by: { ($0.at, $0.index) < ($1.at, $1.index) }) {
            let path = "timeline[\(step.index)]"
            guard step.counts else { kept.append(step); continue }
            if let last = counted.last, step.at.timeIntervalSince(last.at) < WidgetDocument.stepSpacing {
                note("\(path).at", "is \(Int(step.at.timeIntervalSince(last.at))) seconds after timeline[\(last.index)], and steps are at least \(Int(WidgetDocument.stepSpacing / 60)) minutes apart, so it was dropped")
                continue
            }
            guard counted.count < WidgetDocument.stepLimit else {
                note(path, "is past the \(WidgetDocument.stepLimit) steps a timeline holds, and was dropped")
                continue
            }
            kept.append(step)
            counted.append(step)
        }
        return kept
    }

    /// The steps kept, each that scores or that a family's node took, with a note for each id a
    /// step names that no family's node took.
    private func keptSteps() -> [WidgetStep] {
        var kept: [WidgetStep] = []
        for step in pending {
            for id in step.set.keys.sorted() where step.kept[id] == nil && !unsettable.contains("\(step.index).\(id)") {
                let why = ids[id] != nil
                    ? "names a control, which a step does not change, since a tap is looked up by its id"
                    : "names no text, glyph, gauge, progress, shape or chart kept in any family"
                note("timeline[\(step.index)].set.\(id)", why + ", and was not read")
            }
            guard step.relevance != nil || !step.nodes.isEmpty else { continue }
            let data = (try? JSONSerialization.data(withJSONObject: step.kept, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
            kept.append(WidgetStep(at: step.at, nodes: step.nodes, set: String(decoding: data, as: UTF8.self), relevance: step.relevance))
        }
        return kept
    }

    /// The steps already noted for setting nothing a step sets on the node they name, or for
    /// leaving it nothing to draw, by `"<index>.<id>"`, so `keptSteps` does not note them again.
    private var unsettable: Set<String> = []

    /// The node id `fields` carries, for a node of `kind`, or nil with a note when there is none
    /// to keep: one a step cannot set, one that is not a name, or one another node or control has
    /// in this family, or another family has for a control or a node of another kind.
    private func nodeID(_ fields: Fields, _ kind: String) -> String? {
        guard let id = fields.string("id") else { return nil }
        guard WidgetNode.settable[kind] != nil else {
            fields.note("id", "names a \(kind), which no step sets, so it was not kept")
            return nil
        }
        guard WidgetDocument.isName(id) else {
            fields.note("id", "is not a node id ([a-z0-9-], 1 to 32 characters), so it was not kept")
            return nil
        }
        guard !idsInFamily.contains(id) else {
            fields.note("id", "is \(id), which another node or control in this family has, so it was not kept")
            return nil
        }
        if ids[id] != nil {
            fields.note("id", "is \(id), which another family uses for a control, so it was not kept")
            return nil
        }
        if let other = nodeKinds[id], other != kind {
            fields.note("id", "is \(id), which another family uses for a \(other), so it was not kept")
            return nil
        }
        idsInFamily.insert(id)
        nodeKinds[id] = kind
        return id
    }

    /// The node each step that names `id` draws in place of `object`, a node of `kind` as kept
    /// (`WidgetNode.json`, so a read of the kept copy lays the steps on the same fields), from its
    /// moment on: `object` with the fields of every step so far that names `id` laid over it, the
    /// later over the earlier, read as the node is in this family, so a field the reader refuses
    /// falls back to the reader's default as it does in the tree. What the reader says of the
    /// step that it did not say of the node as kept (a field refused, or a field the step's
    /// fields put out of its range, such as a gauge's value under a new `max`) is said once,
    /// under the step's path. The fields kept are the step's own as written, so every read of the
    /// kept copy, in every family, judges them again as this one did.
    private func stepped(_ id: String, _ kind: String, _ object: [String: Any]) -> [(index: Int, node: WidgetNode, fields: [String: Any])] {
        let allowed = WidgetNode.settable[kind] ?? []
        var made: [(index: Int, node: WidgetNode, fields: [String: Any])] = []
        var laid: [String: Any] = [:]
        // What was said of the node as written, and of it under the steps before this one, each
        // without its path, so a step is told only what its own fields brought.
        var heard: Set<Substring>?, heardAdvice: Set<Substring> = []
        for index in pending.indices {
            guard let patch = pending[index].set[id] else { continue }
            let path = "timeline[\(pending[index].index)].set.\(id)"
            var fields: [String: Any] = [:]
            for key in patch.keys.sorted() {
                if allowed.contains(key) { fields[key] = patch[key] }
                else {
                    let said = "\(path).\(key) is not a field a step sets on a \(kind), and was not read; a step sets \(allowed.joined(separator: ", "))"
                    if !notes.contains(said) { notes.append(said) }
                }
            }
            guard !fields.isEmpty else {
                unsettable.insert("\(pending[index].index).\(id)")
                continue
            }
            let before = laid
            laid.merge(fields, uniquingKeysWith: { $1 })
            let mark = notes.count, advised = advice.count
            if heard == nil {
                _ = readStep(kind, object, path)
                heard = Set(notes[mark...].map { $0.dropFirst(path.count) })
                heardAdvice = Set(advice[advised...].map { $0.dropFirst(path.count) })
                notes.removeSubrange(mark...)
                advice.removeSubrange(advised...)
            }
            let node = readStep(kind, object.merging(laid, uniquingKeysWith: { $1 }), path)
            let lines = Array(notes[mark...]), told = Array(advice[advised...])
            notes.removeSubrange(mark...)
            advice.removeSubrange(advised...)
            // A field this step sets is said under it even where an earlier step's was said alike.
            // A field's own notes, a chart's nested ones (`markers[0]`, `x.max`) among them.
            func own(_ line: String) -> Bool { fields.keys.contains { key in [" ", ".", "["].contains { line.hasPrefix("\(path).\(key)\($0)") } } }
            guard let node else {
                // A node the step's fields leave with nothing to draw in this family: the step's
                // fields for it are not read here, and the steps after it lay theirs over the steps
                // before it. Its fields' own refusals are said, and in place of the rest (the node as
                // a whole, what its fields did to others) this; nothing of it is heard for the steps
                // after.
                laid = before
                unsettable.insert("\(pending[index].index).\(id)")
                for line in lines where !notes.contains(line) && own(line) { notes.append(line) }
                let left = "\(path) leaves families.\(family.rawValue)'s \(kind) with nothing to draw, so the step's fields for it there were not read"
                if !notes.contains(left) { notes.append(left) }
                continue
            }
            for line in lines where !notes.contains(line) && (own(line) || !(heard ?? []).contains(line.dropFirst(path.count))) { notes.append(line) }
            heard?.formUnion(lines.map { $0.dropFirst(path.count) })
            // What is advised of the node as written is said there; a step is advised only of what
            // its own fields brought, once.
            for line in told where !advice.contains(line) && !heardAdvice.contains(line.dropFirst(path.count)) { advice.append(line) }
            heardAdvice.formUnion(told.map { $0.dropFirst(path.count) })
            made.append((index, node.withStepID(id), fields))
        }
        return made
    }

    /// A node of a kind a step sets, read from `object` at `path` with nothing counted.
    private func readStep(_ kind: String, _ object: [String: Any], _ path: String) -> WidgetNode? {
        let fields = Fields(object, path, self)
        fields.skip(["id"])
        let made: WidgetNode?
        switch kind {
        case "text": made = .text(text(fields))
        case "glyph": made = glyph(fields)
        case "gauge": made = .gauge(gauge(fields))
        case "progress": made = .progress(progress(fields))
        case "shape": made = .shape(shape(fields))
        case "chart": made = chart(fields)
        default: made = nil
        }
        // A step's node keeps the marks its node is written with: a value marked private stays
        // hidden at every moment a step changes it.
        let marked = made.map { marks($0, fields) }
        fields.finish()
        return marked
    }

    // MARK: A node

    private static let kinds = ["vstack", "hstack", "zstack", "text", "glyph", "image", "gauge", "progress", "shape", "chart",
                                "topo", "spacer", "divider", "button", "toggle", "link"]

    /// One node at `path`, or nil when it is dropped: a kind nothing reads, a control past the
    /// family's budget or with no id, or a node past the depth or the count.
    private func node(_ object: [String: Any], _ path: String, depth: Int, labelOnly: Bool = false) -> WidgetNode? {
        guard let kind = object["kind"] as? String else {
            note(path, "names no kind, and was dropped")
            return nil
        }
        guard Self.kinds.contains(kind) else {
            note(path, "is a \(kind), which is not a kind of node, and was dropped; the kinds are \(Self.kinds.joined(separator: ", "))")
            return nil
        }
        if labelOnly, kind != "text", kind != "glyph" {
            note(path, "is a \(kind), and a control's label holds only text and glyphs, so it was dropped")
            return nil
        }
        guard depth <= WidgetDocument.depthLimit else {
            note(path, "is deeper than \(WidgetDocument.depthLimit) nodes, and was cut")
            return nil
        }
        guard nodes < WidgetDocument.nodeLimit else {
            note(path, "is past the \(WidgetDocument.nodeLimit) nodes a document holds, and was cut")
            return nil
        }
        // A stack and a control are charged before what they hold, as they are counted; every
        // other node once it is read, at what it draws.
        let holder: Int? = switch kind {
        case "vstack", "hstack", "zstack": WidgetArchive.stack
        case "button", "toggle", "link": WidgetArchive.control
        default: nil
        }
        // A control dropped after its label was read gives back its label's bytes with its own,
        // and a node dropped or cut takes its charts' advice with it: none of them is drawn.
        let before = weight, advised = advice.count
        if let holder, !charge(holder, path) { return nil }
        let fields = Fields(object, path, self)
        // A control's id is its own (`control`); any other node's names it to the timeline's steps.
        let isControl = WidgetControl.Kind(rawValue: kind) != nil
        var id: String?
        if labelOnly, object["id"] != nil {
            _ = fields.take("id")
            fields.note("id", "is on a control's label, which no step changes, so it was not kept")
        } else if !isControl, object["id"] != nil {
            id = nodeID(fields, kind)
        }
        var made: WidgetNode?
        switch kind {
        case "vstack", "hstack", "zstack": made = stack(.init(rawValue: kind)!, fields, depth: depth)
        case "text": made = .text(text(fields))
        case "glyph": made = glyph(fields)
        case "image": made = image(fields)
        case "gauge": made = .gauge(gauge(fields))
        case "progress": made = .progress(progress(fields))
        case "shape": made = .shape(shape(fields))
        case "chart": made = chart(fields)
        case "topo": made = .topo(fields.named("pose", WidgetNode.Pose.self) ?? .idle)
        case "spacer": made = .spacer(min: fields.number("min", in: 0...64, "a length in points between 0 and 64") ?? 0)
        case "divider": made = .divider
        default: made = control(.init(rawValue: kind)!, fields, depth: depth)
        }
        if let kept = made { made = marks(kept, fields) } else { fields.skip(["private", "accent"]) }
        fields.finish()
        made = made?.withStepID(id)
        guard let made else {
            weight = before
            advice.removeSubrange(advised...)
            return nil
        }
        // A node a step names is charged at its heaviest, since every entry draws the whole tree.
        // Read over the node as kept, which is what the kept copy holds, so every read agrees.
        let steps = id.map { id in pending.contains { $0.set[id] != nil } ? stepped(id, kind, made.json) : [] } ?? []
        let heaviest = steps.map { WidgetArchive.cost($0.node) }.max() ?? 0
        if holder == nil, !charge(max(WidgetArchive.cost(made), heaviest), path) {
            // An image cut for the archive is not one of the document's images.
            if case .image = made { images -= 1 }
            advice.removeSubrange(advised...)
            return nil
        }
        if let id {
            for (index, node, fields) in steps {
                pending[index].nodes[family, default: [:]][id] = node
                pending[index].kept[id] = fields
            }
        }
        nodes += 1
        return made
    }

    /// `node` with the marks its fields give: a value that is not true or false costs the mark
    /// alone, and a kind that takes none says so and stands.
    private func marks(_ node: WidgetNode, _ fields: Fields) -> WidgetNode {
        guard WidgetNode.markable.contains(node.kind) else {
            if fields.take("private") != nil {
                fields.note("private", "is not read on a \(node.kind), which draws none of the person's values; mark the node that does")
            }
            if fields.take("accent") != nil {
                fields.note("accent", "is not read on a \(node.kind); mark the node that draws the hero")
            }
            return node
        }
        var marks = WidgetMarks()
        if let isPrivate = fields.bool("private") { marks.private = isPrivate }
        if let accent = fields.bool("accent") { marks.accent = accent }
        return node.marked(marks)
    }

    private func stack(_ axis: WidgetNode.Stack.Axis, _ fields: Fields, depth: Int) -> WidgetNode {
        var stack = WidgetNode.Stack(axis: axis)
        stack.spacing = fields.number("spacing", in: 0...32, "a length in points between 0 and 32")
        if let alignment = fields.string("alignment") {
            let cases = WidgetNode.Stack.alignments(axis)
            if cases.contains(alignment) { stack.alignment = alignment }
            else { fields.note("alignment", "is not one of \(cases.joined(separator: ", "))") }
        }
        // The stack counts before its children, so a tree cut at the budget keeps its outer
        // nodes and loses the ones furthest in.
        nodes += 1
        defer { nodes -= 1 }
        if let children = fields.list("children") {
            for (index, child) in children.enumerated() {
                let path = "\(fields.path).children[\(index)]"
                guard let object = child as? [String: Any] else {
                    note(path, "is not a node, and was dropped")
                    continue
                }
                if let node = node(object, path, depth: depth + 1) { stack.children.append(node) }
            }
        }
        return .stack(stack)
    }

    private func text(_ fields: Fields) -> WidgetNode.Text {
        var text = WidgetNode.Text()
        text.text = words(fields, "text") ?? ""
        text.style = fields.named("style", WidgetNode.Text.Style.self) ?? .body
        text.weight = fields.named("weight", WidgetNode.Text.Weight.self)
        text.design = fields.named("design", WidgetNode.Text.Design.self) ?? .default
        text.colour = fields.colour("colour")
        text.lines = fields.number("lines", in: 1...8, "a whole number of lines from 1 to 8", whole: true).map { Int($0) }
        // A text given a clock is a clock whether or not its zone is known, so its date is set
        // aside either way and a bad zone draws the words alone.
        let given = clock(fields), clocked = given.0
        text.clock = given.1
        if let raw = fields.take("date") {
            if clocked { fields.note("date", "is not read: this text was given a clock, which draws the time now or, with no zone it knows, nothing") }
            else if let date = date(raw) { text.date = date } else { fields.note("date", Self.notADate) }
        }
        let dateStyle = fields.named("dateStyle", WidgetNode.Text.DateStyle.self)
        if clocked, dateStyle != nil { fields.note("dateStyle", "is not read: this text was given a clock") }
        text.dateStyle = clocked ? .relative : dateStyle ?? .relative
        let past = words(fields, "past")
        if activity, text.dateStyle == .minutes {
            fields.note("dateStyle", "is minutes, which an activity has no timeline to count down by, so it is drawn relative, with no past; timer counts by itself")
            text.dateStyle = .relative
        } else if text.date != nil, text.dateStyle == .minutes {
            text.past = past
        } else if past != nil {
            fields.note("past", "is what a date drawn as minutes says once it has come, and this text draws none, so it was not read")
        }
        return text
    }

    /// A text's clock: a zone this system knows and a format, the format alone noted.
    /// Whether the text was given a clock, and the clock, nil where its zone is not one.
    private func clock(_ fields: Fields) -> (Bool, WidgetNode.Text.Clock?) {
        typealias Clock = WidgetNode.Text.Clock
        guard let raw = fields.take("clock") else {
            if fields.take("format") != nil { fields.note("format", "is a clock's, and this text has no clock, so it was not read") }
            return (false, nil)
        }
        guard let name = raw as? String, let zone = Clock.zone(name) else {
            let named = (raw as? String).map { "\"\(String($0.prefix(64)).replacingOccurrences(of: "\n", with: " "))\"" } ?? "not text"
            fields.note("clock", "is \(named), not a time zone this system knows (an IANA name such as Europe/London, or UTC), so this text draws its words alone")
            _ = fields.take("format")
            return (true, nil)
        }
        var clock = Clock(zone: zone)
        if let format = fields.take("format") {
            if let text = format as? String, let known = Clock.Format(rawValue: text) { clock.format = known }
            else { fields.note("format", "is not one of \(Clock.Format.allCases.map(\.rawValue).joined(separator: ", ")) (no seconds), so the clock is HH:mm") }
        }
        return (true, clock)
    }

    /// A text's words, cut to the family's length with a note.
    private func words(_ fields: Fields, _ key: String) -> String? {
        guard let words = fields.string(key) else { return nil }
        let limit = family.textLimit
        guard words.count > limit else { return words }
        fields.note(key, "is \(words.count) characters, and a \(family.isAccessory ? "lock-screen" : "home-screen") text holds \(limit), so it was cut")
        return String(words.prefix(limit))
    }

    private func glyph(_ fields: Fields) -> WidgetNode? {
        var symbol = "questionmark"
        if let named = fields.string("symbol") {
            if Self.isSymbol(named) { symbol = named }
            else { fields.note("symbol", "is not an SF Symbol this system has") }
        } else {
            fields.note("symbol", "is missing")
        }
        return .glyph(.init(symbol: symbol, colour: fields.colour("colour"),
                            size: fields.number("size", in: 8...64, "a size in points between 8 and 64") ?? 17))
    }

    static func isSymbol(_ name: String) -> Bool {
        #if canImport(UIKit)
        UIImage(systemName: name) != nil
        #elseif canImport(AppKit)
        NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil
        #else
        false
        #endif
    }

    private func image(_ fields: Fields) -> WidgetNode? {
        guard !activity else {
            fields.note("kind", "is image, and an activity has no images, so it was dropped")
            fields.skip(["name", "fit", "corner", "width", "height"])
            return nil
        }
        guard !polled else {
            fields.note("kind", "is image, and a polled document has no images of its own, so it was dropped")
            fields.skip(["name", "fit", "corner", "width", "height"])
            return nil
        }
        guard let name = fields.string("name"), WidgetDocument.isName(name) else {
            fields.note("name", "is not the name of an image topo widget image put in this slot, and the image was dropped")
            fields.skip(["fit", "corner", "width", "height"])
            return nil
        }
        guard images < WidgetDocument.imageLimit else {
            fields.note("name", "is \(name), past the \(WidgetDocument.imageLimit) images a document holds, and the image was dropped")
            fields.skip(["fit", "corner", "width", "height"])
            return nil
        }
        images += 1
        var image = WidgetNode.Image(name: name, fit: fields.named("fit", WidgetNode.Image.Fit.self) ?? .fit,
                                     corner: fields.number("corner", in: 0...32, "a length in points between 0 and 32") ?? 0)
        image.width = fields.number("width", in: WidgetDocument.sides, "a length in points between 0.5 and 400")
        image.height = fields.number("height", in: WidgetDocument.sides, "a length in points between 0.5 and 400")
        return .image(image)
    }

    private func gauge(_ fields: Fields) -> WidgetNode.Gauge {
        var gauge = WidgetNode.Gauge(value: 0)
        var low = fields.number("min", in: -1e9...1e9, "a number") ?? 0
        var high = fields.number("max", in: -1e9...1e9, "a number") ?? 1
        if !(low < high) {
            fields.note("max", "is not above min, so the gauge runs from 0 to 1")
            (low, high) = (0, 1)
        }
        gauge.min = low
        gauge.max = high
        if let value = fields.number("value", in: -1e9...1e9, "a number") {
            gauge.value = Self.clamp(value, low, high, fields, "value")
        } else {
            gauge.value = low
        }
        gauge.label = fields.label("label")
        gauge.style = fields.named("style", WidgetNode.Gauge.Style.self) ?? .circular
        gauge.colour = fields.colour("colour")
        return gauge
    }

    private func progress(_ fields: Fields) -> WidgetNode.Progress {
        let value = fields.number("value", in: -1e9...1e9, "a number").map { Self.clamp($0, 0, 1, fields, "value") } ?? 0
        var progress = WidgetNode.Progress(value: value, colour: fields.colour("colour"))
        if let raw = fields.take("mark") {
            if let window = raw as? [String: Any], Set(window.keys) == ["from", "to"],
               let from = window["from"].flatMap(date), let to = window["to"].flatMap(date), to > from {
                progress.mark = .init(from: from, to: to)
            } else {
                fields.note("mark", "is not {\"from\": ISO 8601, \"to\": ISO 8601} with the end after the start, so no caret is drawn")
            }
        }
        progress.thickness = fields.number("thickness", in: 1...32, "a thickness in points between 1 and 32")
        progress.track = fields.colour("track")
        return progress
    }

    private func shape(_ fields: Fields) -> WidgetNode.Shape {
        var shape = WidgetNode.Shape(form: fields.named("shape", WidgetNode.Shape.Form.self) ?? .rectangle, colour: fields.colour("colour"))
        shape.width = fields.number("width", in: WidgetDocument.sides, "a length in points between 0.5 and 400")
        shape.height = fields.number("height", in: WidgetDocument.sides, "a length in points between 0.5 and 400")
        if let corner = fields.number("corner", in: 0...32, "a length in points between 0 and 32") {
            if shape.form == .rectangle { shape.corner = corner }
            else { fields.note("corner", "is a rectangle's, and a capsule's ends are round already, so it was not read") }
        }
        return shape
    }

    // MARK: A chart

    /// A chart, or nil when no series or band of it can be drawn. What is wrong with one point, one
    /// marker or one label costs that one; an axis holds everything kept, so nothing is drawn off it.
    private func chart(_ fields: Fields) -> WidgetNode? {
        var chart = WidgetNode.Chart()
        for item in objects(fields, "series", limit: WidgetDocument.seriesLimit) {
            let points = self.points(item, count: 2, "[x, y]").map { WidgetNode.Chart.Point(x: $0[0], y: $0[1]) }
            let series = WidgetNode.Chart.Series(points: points, colour: item.colour("colour"),
                                                 width: item.number("width", in: 0.5...8, "a width in points between 0.5 and 8") ?? 2,
                                                 dashed: item.bool("dashed") ?? false)
            item.finish()
            if points.count > 1 { chart.series.append(series) }
            else { item.note("points", "has fewer than the two points a line needs, so the series was dropped") }
        }
        if let raw = fields.take("band") {
            if let object = raw as? [String: Any] {
                let item = Fields(object, "\(fields.path).band", self)
                let spans = self.points(item, count: 3, "[x, low, high] with low no higher than high") { $0[1] <= $0[2] }
                    .map { WidgetNode.Chart.Band.Span(x: $0[0], low: $0[1], high: $0[2]) }
                let band = WidgetNode.Chart.Band(spans: spans, colour: item.colour("colour"))
                item.finish()
                if spans.count > 1 { chart.band = band }
                else { item.note("points", "has fewer than the two points a band needs, so it was dropped") }
            } else {
                fields.note("band", "is not an object of points, so no band is drawn")
            }
        }
        for item in objects(fields, "markers", limit: WidgetDocument.markLimit) {
            let x = item.take("x").flatMap(charted), y = item.take("y").flatMap(charted)
            let marker = (text: markText(item), side: item.named("side", WidgetNode.Chart.Marker.Side.self) ?? .above, colour: item.colour("colour"))
            item.finish()
            guard let x, let y else {
                note(item.path, "has an x or a y that is not a number within a billion of 0, so the marker was dropped")
                continue
            }
            chart.markers.append(.init(at: .init(x: x, y: y), text: marker.text, side: marker.side, colour: marker.colour))
        }
        let spans = chart.band?.spans ?? []
        let points = chart.series.flatMap(\.points) + chart.markers.map(\.at)
        chart.x = axis(fields, "x", holding: points.map(\.x) + spans.map(\.x))
        chart.y = axis(fields, "y", holding: points.map(\.y) + spans.flatMap { [$0.low, $0.high] })
        stretched(fields, chart)
        guard !chart.series.isEmpty || chart.band != nil else {
            note(fields.path, "is a chart with no series and no band to draw, and was dropped")
            return nil
        }
        return .chart(chart)
    }

    /// Advice when the x axis runs past the series' own x, for the band, a marker or the
    /// document's `min` or `max`: the lines then stop short of the plot's sides by as much, and the
    /// advice names what stretched it and the series' range. It is not a refusal, since all of it
    /// is drawn as written. The y axis is not advised on, since room above and below the lines is
    /// what marker words and a band need. The mind is told when it sets the document; a kept copy
    /// is read without it.
    private func stretched(_ fields: Fields, _ chart: WidgetNode.Chart) {
        let line = chart.series.flatMap(\.points).map(\.x), band = chart.band?.spans.map(\.x) ?? [], marks = chart.markers.map(\.at.x)
        // A series narrower than the least span is drawn on a range of 1 about its middle whatever
        // is beside it, so it has no range of its own to keep to.
        guard source == .mind, let low = line.min(), let high = line.max(), high - low >= WidgetDocument.chartLeastSpan,
              chart.x.min < low || chart.x.max > high else { return }
        let drawn = line + band + marks
        guard let first = drawn.min(), let last = drawn.max() else { return }
        let past = { (values: [Double]) in values.contains { $0 < low || $0 > high } }
        let causes = [past(band) ? "the band" : nil, past(marks) ? "a marker" : nil,
                      chart.x.min < first ? "x.min" : nil, chart.x.max > last ? "x.max" : nil].compactMap { $0 }
        advice.append("\(fields.path).x runs \(chart.x.min) to \(chart.x.max) for \(causes.joined(separator: " and ")), past the series' "
                      + "\(low) to \(high), so the lines stop short of the plot's sides; with the band, the markers and x's min and max "
                      + "within \(low) to \(high) they reach them")
    }

    /// The objects of a list, at most `limit`, one that is not an object dropped alone.
    private func objects(_ fields: Fields, _ key: String, limit: Int) -> [Fields] {
        guard let list = fields.list(key) else { return [] }
        if list.count > limit { fields.note(key, "has \(list.count), and a chart takes \(limit); the rest were dropped") }
        return list.prefix(limit).enumerated().compactMap { index, item in
            let path = "\(fields.path).\(key)[\(index)]"
            guard let object = item as? [String: Any] else { note(path, "is not an object, and was dropped"); return nil }
            return Fields(object, path, self)
        }
    }

    /// A number a chart draws: bounded, so a range of them is finite.
    private func charted(_ raw: Any) -> Double? { finite(raw).flatMap { abs($0) <= WidgetDocument.chartBound ? $0 : nil } }

    /// `points` as rows of `count` numbers in order of their x, the first of an x kept. The rows
    /// refused are one note, since a list of them can be long.
    private func points(_ fields: Fields, count: Int, _ what: String, where holds: ([Double]) -> Bool = { _ in true }) -> [[Double]] {
        guard let list = fields.list("points") else { return [] }
        if list.count > WidgetDocument.pointLimit {
            fields.note("points", "has \(list.count), over the \(WidgetDocument.pointLimit) a line or a band holds; the rest were dropped")
        }
        var seen: Set<Double> = []
        var refused: [Int] = []
        var rows: [[Double]] = []
        for (index, raw) in list.prefix(WidgetDocument.pointLimit).enumerated() {
            let row = (raw as? [Any])?.compactMap(charted) ?? []
            if row.count == count, (raw as? [Any])?.count == count, holds(row), seen.insert(row[0]).inserted { rows.append(row) }
            else { refused.append(index) }
        }
        if let first = refused.first {
            fields.note("points", "has \(refused.count) that \(refused.count == 1 ? "is" : "are") not \(what), of numbers within a billion of 0, each x once, the first at \(first), and dropped")
        }
        return rows.sorted { $0[0] < $1[0] }
    }

    private func markText(_ fields: Fields) -> String? {
        guard let text = fields.string("text") else { return nil }
        let limit = WidgetDocument.markTextLimit
        guard text.count > limit else { return text }
        fields.note("text", "is \(text.count) characters, and a chart's text holds \(limit), so it was cut")
        return String(text.prefix(limit))
    }

    /// One axis: the range asked for, widened with a note to hold `values`, or theirs when none was.
    private func axis(_ fields: Fields, _ key: String, holding values: [Double]) -> WidgetNode.Chart.Axis {
        var axis = WidgetNode.Chart.Axis(min: values.min() ?? 0, max: values.max() ?? 1)
        var item: Fields?
        if let raw = fields.take(key) {
            if let object = raw as? [String: Any] { item = Fields(object, "\(fields.path).\(key)", self) }
            else { fields.note(key, "is not an object of min, max, labels and ticks, so the axis is the points' own") }
        }
        if let item {
            let bounds = -WidgetDocument.chartBound...WidgetDocument.chartBound
            let low = item.number("min", in: bounds, "a number"), high = item.number("max", in: bounds, "a number")
            if let low, let high, low >= high {
                item.note("max", "is not above min, so the axis is the points' own")
            } else {
                if let low {
                    if low > axis.min { item.note("min", "is \(low), above a point at \(axis.min), and the axis starts there") }
                    if low <= axis.min { axis.writtenMin = low }
                    axis.min = min(low, axis.min)
                }
                if let high {
                    if high < axis.max { item.note("max", "is \(high), below a point at \(axis.max), and the axis ends there") }
                    if high >= axis.max { axis.writtenMax = high }
                    axis.max = max(high, axis.max)
                }
            }
        }
        // One value has no range, and one narrower than a millionth is too narrow to hand a chart's
        // scale: either is drawn in a range of 1, centred on it, or at the bound a kept range is
        // read back within, the range of 1 that ends there.
        if axis.max - axis.min < WidgetDocument.chartLeastSpan {
            let bound = WidgetDocument.chartBound, middle = axis.min / 2 + axis.max / 2
            (axis.min, axis.max) = middle + 0.5 > bound ? (bound - 1, bound)
                : middle - 0.5 < -bound ? (-bound, -bound + 1) : (middle - 0.5, middle + 0.5)
        }
        if let item {
            if let raw = item.take("ticks") {
                let range = WidgetDocument.tickLengths
                if let on = raw as? NSNumber, CFGetTypeID(on) == CFBooleanGetTypeID() {
                    axis.ticks = on.boolValue ? WidgetDocument.tickLength : nil
                } else if let length = finite(raw), range.contains(length) {
                    axis.ticks = length
                } else {
                    item.note("ticks", "is not true, false or a length from \(Int(range.lowerBound)) to \(Int(range.upperBound)) points, so no ticks are drawn")
                }
            }
            for label in objects(item, "labels", limit: WidgetDocument.markLimit) {
                let at = label.take("at").flatMap(charted), text = markText(label)
                label.finish()
                guard let at, let text, at >= axis.min, at <= axis.max else {
                    note(label.path, "is not {\"at\": a number on the axis, \"text\": words}, and was dropped")
                    continue
                }
                axis.labels.append(.init(at: at, text: text))
            }
            item.finish()
        }
        return axis
    }

    private static func clamp(_ value: Double, _ low: Double, _ high: Double, _ fields: Fields, _ key: String) -> Double {
        guard value < low || value > high else { return value }
        let drawn = min(max(value, low), high)
        fields.note(key, "is \(value), outside \(low) to \(high), and is drawn at \(drawn)")
        return drawn
    }

    // MARK: Controls

    private func control(_ kind: WidgetControl.Kind, _ fields: Fields, depth: Int) -> WidgetNode? {
        guard !activity || (takesButtons && kind == .button) else {
            fields.note("kind", takesButtons
                ? "is \(kind.rawValue), and an activity draws no control but a button, so it was dropped"
                : "is \(kind.rawValue), and this region of an activity draws no control (lockScreen and islandExpanded draw buttons), so it was dropped")
            fields.skip(["id", "label", "action", "on", "unlock"])
            return nil
        }
        guard !polled else {
            fields.note("kind", "is \(kind.rawValue), and a polled document draws no control, since a tap is judged against the slot's set document, so it was dropped")
            fields.skip(["id", "label", "action", "on", "unlock"])
            return nil
        }
        guard let id = fields.string("id"), WidgetDocument.isName(id) else {
            fields.note("id", "is not a control id ([a-z0-9-], 1 to 32 characters), and the \(kind.rawValue) was dropped")
            fields.skip(["label", "action", "on", "unlock"])
            return nil
        }
        guard !idsInFamily.contains(id) else {
            fields.note("id", "is \(id), which another control or node in this family has, and the \(kind.rawValue) was dropped")
            fields.skip(["label", "action", "on", "unlock"])
            return nil
        }
        guard controls < WidgetDocument.controlLimit else {
            fields.note("id", "is \(id), past the \(WidgetDocument.controlLimit) controls a family holds, and the \(kind.rawValue) was dropped")
            fields.skip(["label", "action", "on", "unlock"])
            return nil
        }
        // The control counts before its label, as a stack before its children, and each word of
        // the label is a node against the same budget; a control needs room for one word.
        guard nodes + 1 < WidgetDocument.nodeLimit else {
            fields.note("id", "is \(id), and a control and its label are past the \(WidgetDocument.nodeLimit) nodes a document holds, so the \(kind.rawValue) was cut")
            fields.skip(["label", "action", "on", "unlock"])
            return nil
        }
        nodes += 1
        defer { nodes -= 1 }
        var label: [WidgetNode] = []
        if let raw = fields.take("label") {
            let entries = (raw as? [Any]) ?? [raw]
            for (index, entry) in entries.enumerated() {
                let path = "\(fields.path).label[\(index)]"
                if let words = entry as? String {
                    guard nodes < WidgetDocument.nodeLimit else {
                        note(path, "is past the \(WidgetDocument.nodeLimit) nodes a document holds, and was cut")
                        continue
                    }
                    let word = WidgetNode.text(.init(text: String(words.prefix(WidgetDocument.labelLimit))))
                    guard charge(WidgetArchive.cost(word), path) else { continue }
                    nodes += 1
                    if words.count > WidgetDocument.labelLimit {
                        note(path, "is \(words.count) characters, and a label holds \(WidgetDocument.labelLimit), so it was cut")
                    }
                    label.append(word)
                } else if let object = entry as? [String: Any], let node = node(object, path, depth: depth + 1, labelOnly: true) {
                    label.append(node)
                } else if !(entry is [String: Any]) {
                    note(path, "is not text or a node, and was dropped")
                }
            }
        }
        if label.isEmpty {
            let word = WidgetNode.text(.init(text: id))
            guard charge(WidgetArchive.cost(word), "\(fields.path).label") else {
                fields.skip(["action", "on", "unlock"])
                return nil
            }
            fields.note("label", "draws nothing, so the control is labelled with its id")
            label = [word]
            nodes += 1
        }
        let allowing: Set<String> = switch kind {
        case .link: ["turn", "open", "url"]
        case .button: ["turn", "open", "run", "request", "url"]
        case .toggle: ["turn", "open", "run", "request"]
        }
        var action = WidgetAction.open
        if let raw = fields.take("action") {
            action = self.action(raw, "\(fields.path).action", allowing: allowing, toggle: kind == .toggle)
        } else {
            fields.note("action", "is missing, so a tap opens Topo")
        }
        var control = WidgetControl(kind: kind, id: id, label: label, action: action)
        if kind == .toggle {
            control.on = fields.bool("on") ?? false
            if case .run(let argv) = action {
                // Judged in both completed forms: the state is appended at the tap.
                for state in ["on", "off"] {
                    if let why = WidgetAction.refusal(argv + [state]) {
                        note("\(fields.path).action", "with \(state) appended \(why), so a tap opens Topo")
                        control.action = .open
                        break
                    }
                }
            }
        } else {
            fields.skip(["on"])
        }
        // What the document asked for, or what the action asks for itself; a kept copy says it.
        control.unlock = (fields.bool("unlock") ?? false) || control.action.unlockReason != nil
        if let other = nodeKinds[id] {
            fields.note("id", "is \(id), which another family uses for a \(other), and the \(kind.rawValue) was dropped")
            return nil
        }
        if let earlier = ids[id], earlier != control {
            fields.note("id", "is \(id), which another family uses for a different control, and the \(kind.rawValue) was dropped")
            return nil
        }
        ids[id] = control
        idsInFamily.insert(id)
        controls += 1
        return .control(control)
    }

    /// An action, or `open` with a note: a tap on a control whose action was refused brings Topo
    /// forward and does nothing else.
    private func action(_ raw: Any, _ path: String, allowing: Set<String>, toggle: Bool = false) -> WidgetAction {
        guard let object = raw as? [String: Any] else {
            note(path, "is not an object naming a kind, so a tap opens Topo")
            return .open
        }
        let fields = Fields(object, path, self)
        defer { fields.finish() }
        let every = ["turn", "open", "run", "request", "url"]
        guard let kind = fields.string("kind"), every.contains(kind) else {
            fields.note("kind", "is not one of \(every.joined(separator: ", ")), so a tap opens Topo")
            fields.skip(Array(object.keys))
            return .open
        }
        guard allowing.contains(kind) else {
            fields.note("kind", "is \(kind), which this takes no \(kind) of, so a tap opens Topo")
            fields.skip(Array(object.keys))
            return .open
        }
        switch kind {
        case "turn":
            guard let say = fields.string("say") else { return .turn(say: nil) }
            guard (1...WidgetDocument.sayLimit).contains(say.count) else {
                fields.note("say", "is \(say.count) characters, and a turn says 1 to \(WidgetDocument.sayLimit), so it says it was tapped")
                return .turn(say: nil)
            }
            return .turn(say: say)
        case "run":
            guard let list = fields.take("topo") as? [Any], let argv = list as? [String] else {
                fields.note("topo", "is not a list of the words after topo, so a tap opens Topo")
                return .open
            }
            if let why = WidgetAction.refusal(argv) {
                fields.note("topo", "\(why), so a tap opens Topo")
                return .open
            }
            return .run(argv)
        case "request":
            // The request's reader judges every field of it, an unknown one included.
            fields.skip(Array(object.keys))
            do {
                return .request(try ControlRequest.read(object, toggle: toggle, besides: ["kind"]))
            } catch {
                fields.note(error.key, "\(error.why), so a tap opens Topo")
                return .open
            }
        case "url":
            let (url, why) = WidgetAction.url(fields.take("url"))
            guard let url else {
                fields.note("url", "\(why ?? "is not a URL"), so a tap opens Topo")
                return .open
            }
            return .url(url)
        default:
            return .open
        }
    }

    // MARK: Values

    static let notAColour = "is not a colour: a Theme token (\(WidgetColour.Token.allCases.map(\.rawValue).joined(separator: ", "))), \"#RRGGBB\" or \"#RRGGBBAA\" (the last two digits its opacity), or a pair of them for light and dark"
    static let notADate = "is not an ISO 8601 date and time"

    func date(_ raw: Any) -> Date? {
        guard let text = raw as? String else { return nil }
        return Self.dates.date(from: text) ?? Self.fractionalDates.date(from: text)
    }

    func finite(_ value: Any) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        return double.isFinite ? double : nil
    }

    func integer(_ value: Any) -> Int? {
        guard let number = finite(value), number == number.rounded(), abs(number) < 1e15 else { return nil }
        return Int(number)
    }

    /// The fields of one object, read one key at a time, and every key nobody asked for noted.
    fileprivate final class Fields {
        let path: String
        private let object: [String: Any]
        private let reader: WidgetReader
        private var asked: Set<String> = ["kind"]

        init(_ object: [String: Any], _ path: String, _ reader: WidgetReader) {
            self.object = object
            self.path = path
            self.reader = reader
        }

        func note(_ key: String, _ why: String) { reader.note("\(path).\(key)", why) }

        func take(_ key: String) -> Any? {
            asked.insert(key)
            guard let value = object[key] else { return nil }
            if value is NSNull { note(key, "is null"); return nil }
            return value
        }

        /// Keys a dropped node or action would have read, so they are not noted again as unknown.
        func skip(_ keys: [String]) { asked.formUnion(keys) }

        func finish() {
            for key in object.keys.sorted() where !asked.contains(key) {
                note(key, "is not a field of this node")
            }
        }

        func string(_ key: String) -> String? {
            guard let raw = take(key) else { return nil }
            guard let text = raw as? String else { note(key, "is not text"); return nil }
            return text
        }

        func label(_ key: String) -> String? {
            guard let text = string(key) else { return nil }
            guard text.count <= WidgetDocument.labelLimit else {
                note(key, "is \(text.count) characters, and a label holds \(WidgetDocument.labelLimit), so it was cut")
                return String(text.prefix(WidgetDocument.labelLimit))
            }
            return text
        }

        func list(_ key: String) -> [Any]? {
            guard let raw = take(key) else { return nil }
            guard let list = raw as? [Any] else { note(key, "is not a list"); return nil }
            return list
        }

        func bool(_ key: String) -> Bool? {
            guard let raw = take(key) else { return nil }
            guard let number = raw as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
                note(key, "is not true or false"); return nil
            }
            return number.boolValue
        }

        func number(_ key: String, in range: ClosedRange<Double>, _ what: String, whole: Bool = false) -> Double? {
            guard let raw = take(key) else { return nil }
            guard let number = reader.finite(raw), !whole || number == number.rounded() else {
                note(key, "is not \(what)"); return nil
            }
            guard range.contains(number) else {
                note(key, "is \(number), and is read as \(what)"); return nil
            }
            return number
        }

        func named<T: RawRepresentable & CaseIterable>(_ key: String, _ type: T.Type) -> T? where T.RawValue == String {
            guard let raw = take(key) else { return nil }
            guard let text = raw as? String, let value = T(rawValue: text) else {
                note(key, "is not one of \(T.allCases.map(\.rawValue).joined(separator: ", "))"); return nil
            }
            return value
        }

        func colour(_ key: String) -> WidgetColour? {
            guard let raw = take(key) else { return nil }
            guard let colour = WidgetColour(raw) else { note(key, WidgetReader.notAColour); return nil }
            return colour
        }
    }
}
#endif
