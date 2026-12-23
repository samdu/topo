import AppIntents
import Foundation
import WidgetKit

/// What the extension draws for a placed widget, compiled into the app as well so the suites can
/// hold what an entry carries.
struct SurfaceEntry: TimelineEntry, Sendable {
    let date: Date
    let surface: Surface

    /// How relevant the drawn document is at the entry's moment, which orders the Smart Stack, for
    /// as long as that score holds: to the next step that changes it, or the slot's `until`, or
    /// `WidgetTimeline.scoreHold` where neither is ahead.
    var relevance: TimelineEntryRelevance? {
        guard case .drawn(_, let context, _, _) = surface, let score = context.relevance else { return nil }
        let end = context.scores.first { $0.at > date }?.at ?? .distantFuture
        let held = min(end, context.until ?? .distantFuture)
        return TimelineEntryRelevance(score: Float(score), duration: held == .distantFuture ? WidgetTimeline.scoreHold : held.timeIntervalSince(date))
    }
}

/// What one entry draws. Only the tree for the entry's family is carried, so a lock-screen entry
/// of the default holds nothing the default kept off the lock screen.
enum Surface: Sendable {
    case drawn(node: WidgetNode, context: WidgetContext, tint: WidgetColour?, tap: WidgetAction?)
    /// Nothing written: the phone is signed out, or has never been signed in.
    case signedOut

    /// The same drawing at another moment: where the carets fall, what the minutes count to, and
    /// the step of the document's timeline that holds then (`WidgetContext.stages`), and how
    /// relevant it is then (`WidgetContext.scores`).
    func at(_ moment: Date) -> Surface {
        guard case .drawn(let node, var context, let tint, let tap) = self else { return self }
        context.now = moment
        let staged = context.stages.last { $0.at <= moment }?.node ?? node
        context.relevance = context.scores.last { $0.at <= moment }?.score ?? context.relevance
        return .drawn(node: staged, context: context, tint: tint, tap: tap)
    }
}

struct SurfaceProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> SurfaceEntry {
        SurfaceEntry(date: Date(), surface: .drawn(node: .topo(.idle), context: WidgetContext(slot: SurfaceStore.defaultSlot, revision: 0,
                                                                                          family: .default), tint: nil, tap: nil))
    }

    func snapshot(for configuration: SurfaceConfiguration, in context: Context) async -> SurfaceEntry {
        #if os(iOS)
        Self.keepSize(context.displaySize, family: context.family, inGallery: context.isPreview)
        #endif
        return SurfaceEntry(date: Date(), surface: Self.surface(slot: configuration.slot, family: WidgetFamilyName(context.family), at: Date()))
    }

    /// A polled slot's fetch is made here, when one is due, before its entries (`SlotPoll`); the
    /// snapshot never fetches, and draws what is kept.
    func timeline(for configuration: SurfaceConfiguration, in context: Context) async -> Timeline<SurfaceEntry> {
        #if os(iOS)
        Self.keepSize(context.displaySize, family: context.family, inGallery: context.isPreview)
        await Self.poll(slot: configuration.slot)
        #endif
        return Self.timeline(slot: configuration.slot, family: WidgetFamilyName(context.family), now: Date())
    }

    #if os(iOS)
    /// Keeps the size WidgetKit draws a placed widget at, for the app to lay documents out at
    /// (`SurfaceStore.keepSize`): Apple's table lists no phone newer than itself. The gallery's
    /// size is not a placed widget's, and the extra large has no family of its own here. A size
    /// that cannot be written is told again at the next timeline.
    static func keepSize(_ size: CGSize, family: WidgetFamily, inGallery: Bool, store: SurfaceStore? = SurfaceStore.shared(), now: Date = Date()) {
        let name = WidgetFamilyName(family)
        guard !inGallery, family != .systemExtraLarge, name != .default else { return }
        _ = try? store?.keepSize(size, family: name, now: now)
    }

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

    /// The timeline's sizes, which are `WidgetTimeline`'s (in `Apps/Shared`, so `topo widget set`
    /// on the phone's mind and the hub's says what this provider makes).
    static let entryLimit = WidgetTimeline.entryLimit
    static let markStep = WidgetTimeline.markStep
    static let markHorizon = WidgetTimeline.markHorizon
    static let minuteEntries = WidgetTimeline.minuteEntries
    static let minuteTimes = WidgetTimeline.minuteTimes

    /// One entry now, one at each moment `WidgetTimeline.plan` keeps (a caret's, a minute's, a
    /// step's), each the same drawing at its own moment with the step that holds then, and one at
    /// the slot's `until` when it has one, after which the default is drawn. The provider is asked
    /// again when the plan says; a document with nothing to move, or whose times have all come,
    /// is read again only when the app reloads it. A polled slot is asked again by its poll's
    /// next fetch too (`pollDue`).
    static func timeline(slot: String?, family: WidgetFamilyName, now: Date,
                         store: SurfaceStore? = SurfaceStore.shared()) -> Timeline<SurfaceEntry> {
        let current = SurfaceEntry(date: now, surface: surface(slot: slot, family: family, at: now, store: store))
        let until = slot.flatMap { store?.read(slot: $0)?.document.until }.flatMap { $0 > now ? $0 : nil }
        let plan: WidgetTimeline.Plan
        if case .drawn(let node, let context, _, _) = current.surface {
            plan = WidgetTimeline.plan(node, steps: context.stages.map(\.at) + context.scores.map(\.at), now: now, until: until)
        } else {
            plan = WidgetTimeline.Plan()
        }
        var entries = [current] + plan.moments.map { SurfaceEntry(date: $0, surface: current.surface.at($0)) }
        var refresh = plan.refresh
        if let slot, let store, let due = pollDue(slot: slot, store: store, now: now) { refresh = min(refresh ?? due, due) }
        if let until {
            entries.append(SurfaceEntry(date: until, surface: surface(slot: slot, family: family, at: until, store: store)))
            return Timeline(entries: entries, policy: .after(min(refresh ?? until, until)))
        }
        return Timeline(entries: entries, policy: refresh.map { .after($0) } ?? .never)
    }

    /// `WidgetTimeline.minuteMoments` of what is drawn.
    static func minuteMoments(_ surface: Surface, after now: Date, before end: Date) -> [Date] {
        guard case .drawn(let node, _, _, _) = surface else { return [] }
        return WidgetTimeline.minuteMoments(node, after: now, before: end)
    }

    /// The least time a polled slot's timeline is asked for again in, so a fetch that keeps failing
    /// asks WidgetKit no more often than this.
    static let pollLeast: TimeInterval = 60

    /// When a polled slot's next fetch is due: its last try's time and `every` minutes, or at
    /// once when the poll changed since that try, at least
    /// `pollLeast` from now; nil for a slot that polls nothing, and on the watch, which fetches none.
    static func pollDue(slot: String, store: SurfaceStore, now: Date) -> Date? {
        #if os(watchOS)
        return nil
        #else
        guard let poll = store.read(slot: slot)?.document.poll else { return nil }
        let record = store.polls()[slot]
        if record?.overtaken == true { return now.addingTimeInterval(pollLeast) }
        let last = record.flatMap { $0.url == poll.url ? $0.attempted : nil } ?? now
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

    /// `WidgetTimeline.markEnd` of what is drawn.
    static func markEnd(_ surface: Surface, after now: Date) -> Date? {
        guard case .drawn(let node, _, _, _) = surface else { return nil }
        return WidgetTimeline.markEnd(node, after: now)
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
        guard let node = document.tree(for: family, at: date) else { return nil }
        var images: [String: Data] = [:]
        node.walk { each in
            if case .image(let image) = each, images[image.name] == nil {
                images[image.name] = read(image.name)
            }
        }
        let context = WidgetContext(slot: slot, revision: document.revision, family: family, images: images,
                                    privateText: privateText, failed: failed(),
                                    relevance: document.relevance(at: date), now: date,
                                    stages: document.stages(for: family, after: date),
                                    scores: document.scores(after: date), until: document.until)
        return .drawn(node: node, context: context, tint: document.tint, tap: document.tap)
    }
}
