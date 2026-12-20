import AppIntents
import Foundation
import WidgetKit

/// What the extension draws for a placed widget, compiled into the app as well so the suites can
/// hold what an entry carries.
struct SurfaceEntry: TimelineEntry, Sendable {
    let date: Date
    let surface: Surface

    /// The drawn document's `relevance`, which orders the Smart Stack.
    var relevance: TimelineEntryRelevance? {
        guard case .drawn(_, let context, _, _) = surface, let score = context.relevance else { return nil }
        return TimelineEntryRelevance(score: Float(score))
    }
}

/// What one entry draws. Only the tree for the entry's family is carried, so a lock-screen entry
/// of the default holds nothing the default kept off the lock screen.
enum Surface: Sendable {
    case drawn(node: WidgetNode, context: WidgetContext, tint: WidgetColour?, tap: WidgetAction?)
    /// Nothing written: the phone is signed out, or has never been signed in.
    case signedOut

    /// The same drawing at another moment: where the carets fall and what the minutes count to are
    /// all that differs.
    func at(_ moment: Date) -> Surface {
        guard case .drawn(let node, var context, let tint, let tap) = self else { return self }
        context.now = moment
        return .drawn(node: node, context: context, tint: tint, tap: tap)
    }
}

struct SurfaceProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> SurfaceEntry {
        SurfaceEntry(date: Date(), surface: .drawn(node: .topo(.idle), context: WidgetContext(slot: SurfaceStore.defaultSlot, revision: 0,
                                                                                          family: .default), tint: nil, tap: nil))
    }

    func snapshot(for configuration: SurfaceConfiguration, in context: Context) async -> SurfaceEntry {
        SurfaceEntry(date: Date(), surface: Self.surface(slot: configuration.slot, family: WidgetFamilyName(context.family), at: Date()))
    }

    /// A polled slot's fetch is made here, when one is due, before its entries (`SlotPoll`); the
    /// snapshot never fetches, and draws what is kept.
    func timeline(for configuration: SurfaceConfiguration, in context: Context) async -> Timeline<SurfaceEntry> {
        #if os(iOS)
        await Self.poll(slot: configuration.slot)
        #endif
        return Self.timeline(slot: configuration.slot, family: WidgetFamilyName(context.family), now: Date())
    }

    #if os(iOS)
    /// The fetch a timeline for `slot` makes first: its own poll's, when it polls, and nothing of
    /// any other slot's, so two slots fetch two URLs and two widgets on one slot share its fetch.
    static func poll(slot: String?, store: SurfaceStore? = SurfaceStore.shared(),
                     poller: (SurfaceStore) -> SlotPoll = { SlotPoll(store: $0) }) async {
        guard let slot, let store, let poll = store.read(slot: slot)?.document.poll else { return }
        await poller(store).refresh(slot: slot, poll: poll)
    }
    #endif

    #if os(watchOS)
    /// A watch face has no configuration sheet, so each slot the watch holds is offered as a
    /// widget of its own, the app's default first.
    func recommendations() -> [AppIntentRecommendation<SurfaceConfiguration>] {
        let slots = SurfaceStore.shared()?.slots() ?? []
        return [AppIntentRecommendation(intent: SurfaceConfiguration(), description: "Topo")]
            + slots.map { AppIntentRecommendation(intent: SurfaceConfiguration(slot: $0), description: $0) }
    }

    /// A placed `TopoSurface` rises in the Smart Stack when a context its slot names holds.
    @available(watchOS 11, *)
    func relevance() async -> WidgetRelevance<SurfaceConfiguration> {
        WidgetRelevance(WatchRelevance.contexts().map {
            WidgetRelevanceAttribute(configuration: SurfaceConfiguration(slot: $0.slot), context: $0.context.context)
        })
    }
    #endif

    /// The most entries one timeline holds. WidgetKit archives every entry's view, in light and
    /// in dark, and chronod refuses a timeline whose archive passes `archiveLimit` (`reload: failed
    /// with too large timeline archive <bytes>`, then `CHSErrorDomain` 1050), which leaves the
    /// widget its grey placeholder with nothing logged by Topo (#1015). The heaviest document
    /// measured on the iOS 27.3 simulator, three 500-point charts with markers and labels,
    /// archives at about 158 KB an entry, and the issue's document archived once at twice its
    /// usual size, on its first placement on that simulator (not again after an erase), so
    /// `heaviestEntry` is twice that and this many of it fit. Outside this bound: four bare
    /// 500-point charts also fit the reader's 16 KB and, unmeasured, would be over it at twice
    /// their size; and images, each archived once at the size of the PNG kept, whatever the number
    /// of entries.
    static let entryLimit = 32
    /// chronod's ceiling on a timeline's archive, bracketed on the iOS 27.3 simulator: 10,338,952
    /// bytes archived and 10,778,792 were refused.
    static let archiveLimit = 10 * 1024 * 1024
    static let heaviestEntry = 2 * 158_000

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

    /// One entry now; while a progress bar's mark runs, one every `markStep` with the caret moved
    /// on, up to the last mark's end or `markHorizon`; while a text counts the minutes to a time
    /// ahead, one at each moment its number changes (`minuteMoments`); and one at the slot's
    /// `until` when it has one, after which the default is drawn. The provider is asked again at
    /// the earliest of the caret's last entry, the last of minutes cut at `minuteEntries`, and
    /// `until`, so what runs past its entries keeps moving under a later `until`. A caret's and
    /// minutes' entries together past what `entryLimit` leaves beside now and `until` are cut
    /// there, the earliest kept, and the provider is asked again at the last kept. A polled slot
    /// is asked again by its poll's next fetch too (`pollDue`). A document with none of them, or
    /// whose times have all come, is read again only when the app reloads it.
    static func timeline(slot: String?, family: WidgetFamilyName, now: Date,
                         store: SurfaceStore? = SurfaceStore.shared()) -> Timeline<SurfaceEntry> {
        let current = SurfaceEntry(date: now, surface: surface(slot: slot, family: family, at: now, store: store))
        let until = slot.flatMap { store?.read(slot: $0)?.document.until }.flatMap { $0 > now ? $0 : nil }
        var moments: Set<Date> = []
        var refresh: Date?
        if let end = markEnd(current.surface, after: now) {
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
        let minutes = minuteMoments(current.surface, after: now, before: until ?? .distantFuture)
        moments.formUnion(minutes)
        if minutes.count == minuteEntries, let last = minutes.last { refresh = min(refresh ?? last, last) }
        if let slot, let store, let due = pollDue(slot: slot, store: store, now: now) { refresh = min(refresh ?? due, due) }
        // The moments are cut, the entry now and the one at `until` always kept, so the default is
        // drawn at `until` whether or not a reload comes first.
        var kept = moments.sorted()
        let room = entryLimit - 1 - (until == nil ? 0 : 1)
        if kept.count > room {
            kept.removeLast(kept.count - room)
            if let last = kept.last { refresh = min(refresh ?? last, last) }
        }
        var entries = [current] + kept.map { SurfaceEntry(date: $0, surface: current.surface.at($0)) }
        if let until {
            entries.append(SurfaceEntry(date: until, surface: surface(slot: slot, family: family, at: until, store: store)))
            return Timeline(entries: entries, policy: .after(min(refresh ?? until, until)))
        }
        return Timeline(entries: entries, policy: refresh.map { .after($0) } ?? .never)
    }

    /// The moments after `now` and before `end` at which a text drawn as `minutes` changes, in
    /// order: every one of every time's when they fit in `minuteEntries`, and otherwise that many of
    /// the soonest `minuteTimes` times still ahead at each.
    static func minuteMoments(_ surface: Surface, after now: Date, before end: Date) -> [Date] {
        guard case .drawn(let node, _, _, _) = surface else { return [] }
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

    /// The least time a polled slot's timeline is asked for again in, so a fetch that keeps failing
    /// asks WidgetKit no more often than this.
    static let pollLeast: TimeInterval = 60

    /// When a polled slot's next fetch is due: its last try's time and `every` minutes, at least
    /// `pollLeast` from now; nil for a slot that polls nothing, and on the watch, which fetches none.
    static func pollDue(slot: String, store: SurfaceStore, now: Date) -> Date? {
        #if os(watchOS)
        return nil
        #else
        guard let poll = store.read(slot: slot)?.document.poll else { return nil }
        let last = store.polls()[slot].flatMap { $0.url == poll.url ? $0.attempted : nil } ?? now
        return max(last.addingTimeInterval(TimeInterval(poll.every * 60)), now.addingTimeInterval(pollLeast))
        #endif
    }

    /// What a polled slot draws: the document its poll fetched, with the set document's revision,
    /// whole-widget `tap`, `until`, `relevant` and `poll`, since a tap is judged against the slot
    /// and its timeline ends at the slot's `until`.
    static func drawing(_ polled: WidgetDocument, over set: WidgetDocument) -> WidgetDocument {
        var drawn = polled
        drawn.revision = set.revision
        drawn.tap = set.tap
        drawn.until = set.until
        drawn.relevant = set.relevant
        drawn.relevance = polled.relevance ?? set.relevance
        drawn.poll = set.poll
        return drawn
    }

    /// The latest end of a mark still running after `now` in what is drawn, or nil.
    static func markEnd(_ surface: Surface, after now: Date) -> Date? {
        guard case .drawn(let node, _, _, _) = surface else { return nil }
        var end: Date?
        node.walk { each in
            if case .progress(let progress) = each, let mark = progress.mark, mark.to > now {
                end = max(end ?? mark.to, mark.to)
            }
        }
        return end
    }

    /// The slot's tree for `family` while it has one and its `until` has not passed; the default's
    /// otherwise; signed out when neither is there. A polled slot draws the document its poll last
    /// fetched from the URL it polls now (`drawing`), and its set document where none was, or
    /// where the fetched one has no tree for the family: a poll that fails never takes the
    /// slot's drawing away.
    static func surface(slot: String?, family: WidgetFamilyName, at date: Date,
                        store: SurfaceStore? = SurfaceStore.shared()) -> Surface {
        guard let store else { return .signedOut }
        for name in [slot, SurfaceStore.defaultSlot].compactMap({ $0 }) {
            guard let reading = store.read(slot: name), reading.readable else { continue }
            let set = reading.document
            let isDefault = name == SurfaceStore.defaultSlot
            let polled = set.poll.flatMap { store.polled(slot: name, url: $0.url) }.map { drawing($0.document, over: set) }
            for document in [polled, set].compactMap({ $0 }) {
                if let surface = surface(document: document, slot: name, family: family, at: date,
                                         images: { store.imageData(slot: name, name: $0) },
                                         failed: { store.failed(slot: name, revision: document.revision) },
                                         privateText: isDefault && !family.isAccessory) {
                    return surface
                }
            }
        }
        return .signedOut
    }

    /// What `document` draws for `family` at `date` as slot `slot`: its tree for the family (the
    /// `default`'s where it has none of its own) with the images it names, read by `images`, and
    /// the controls `failed` names; nil when its `until` has passed or it has no tree
    /// for the family, whether the document is read from the group or is in no slot.
    static func surface(document: WidgetDocument, slot: String, family: WidgetFamilyName, at date: Date,
                        images read: (String) -> Data?, failed: () -> Set<String> = { [] },
                        privateText: Bool = false) -> Surface? {
        if let until = document.until, until <= date { return nil }
        guard let node = document.tree(for: family) else { return nil }
        var images: [String: Data] = [:]
        node.walk { each in
            if case .image(let image) = each, images[image.name] == nil {
                images[image.name] = read(image.name)
            }
        }
        let context = WidgetContext(slot: slot, revision: document.revision, family: family, images: images,
                                    privateText: privateText, failed: failed(),
                                    relevance: document.relevance, now: date)
        return .drawn(node: node, context: context, tint: document.tint, tap: document.tap)
    }
}
