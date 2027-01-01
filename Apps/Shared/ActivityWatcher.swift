// The hub's watch of the polled activities' sources. In this folder, as `HubActivityTool` is, so
// that the phone's suite holds it: the hub's app has no tests.
#if canImport(TopoTools) && (os(iOS) || os(macOS))
import Foundation
import TopoCore
import TopoTools

/// Fetches the source of every polled Live Activity a phone asked to have watched (`ActivityWatch`)
/// and posts what changed (`ActivityPosts`), so the activity moves while the phone's Topo is
/// suspended (`docs/widgets.md`, *Watched from the hub*).
///
/// Nothing is kept between rounds. Each reads the requests and the posts from the zone and goes by
/// those alone: what was last posted, or what the phone wrote it was showing, is what a fetch is
/// compared with, and when the last post was made is what the next one waits on. So a hub that
/// restarts, or takes over from another, carries on where the records are, and a request deleted is
/// a source no longer fetched.
struct ActivityWatcher: Sendable {
    static let interval: Duration = .seconds(20)
    /// How long after the last post, whichever activity's, a change waits to be posted with what
    /// follows it: the system allows the app a few silent pushes an hour, not each activity. An end
    /// waits for nothing.
    static let spacing: TimeInterval = 120
    /// An estimate that moved by less says nothing new.
    static let estimate: TimeInterval = 120
    /// How long iCloud is given to answer each save and delete.
    static let bound: TimeInterval = 8

    /// What an `until` that has come is posted as: nothing but the push, for the phone ends an
    /// activity past its `until` at any wake (`ActivityKeeper.resume`). The phone has the last word
    /// on when that is, since a later `until` may not have reached the request; an end would not ask it.
    static let wake = ActivityPost.Ask.update(json: "{}")

    let hub: DeviceID
    let database: any ZoneDatabase
    /// Whether this hub is the person's mind now: it holds the lease.
    let holds: @Sendable () async -> Bool
    var fetcher: any TrackerFetcher = URLTrackerFetcher()
    var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    var now: @Sendable () -> Date = { Date() }

    func run() async {
        while !Task.isCancelled {
            await round()
            try? await sleep(Self.interval)
        }
    }

    /// One look at every request.
    func round() async {
        guard await holds(), let records = try? await database.records(ofType: RemoteCall.recordType) else { return }
        let requests = Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        let expired = Set(ActivityPosts.expired(in: records, at: now()))
        var posts: [String: ActivityPost] = [:]
        var watches: [ActivityWatch] = []
        for record in records where !expired.contains(record.id) {
            if let watch = ActivityWatch(record: record) { watches.append(watch) }
            else if let post = ActivityPost(record: record) { posts[post.activity] = post }
        }
        // An end is the last thing an activity is sent, whoever posted it.
        let over = watches.filter { posts[$0.activity]?.isEnd ?? false }.map { ActivityWatch.recordID(for: $0.activity) }
        await delete(expired.union(over))
        watches.removeAll { posts[$0.activity]?.isEnd ?? false }
        guard !watches.isEmpty else { return }

        let looked = now()
        let trackers = await fetched(watches.filter { watch in
            Self.until(of: watch, after: posts[watch.activity]).map { $0 > looked } ?? true
        })
        let moment = now()
        let last = posts.values.map(\.postedAt).max()
        // A post dated ahead is another clock's, and nothing waits on it.
        let waits = last.map { (0..<Self.spacing).contains(moment.timeIntervalSince($0)) } ?? false
        for watch in watches {
            let step = Self.step(for: watch, after: posts[watch.activity], tracker: trackers[watch.activity], now: moment)
            guard let ask = step, !waits || ask.isEnd || ask == Self.wake else { continue }
            // The fetches may have taken seconds: the mind may be another device's by now.
            guard await holds() else { return }
            // This post takes the place of the one that carries a later `until`, so the request has it first.
            let id = ActivityWatch.recordID(for: watch.activity)
            if let until = Self.until(of: watch, after: posts[watch.activity]), until != watch.until {
                guard let request = requests[id],
                      (try? await ActivityWatch.move(request, until: until, in: database.answering(within: Self.bound))) == true else { continue }
                guard await holds() else { return }
            }
            do {
                _ = try await ActivityPosts.post(ask, for: watch.activity, from: hub, in: database.answering(within: Self.bound), now: moment)
                Perf.mark("hub.activity.watched end=\(ask.isEnd)")
            } catch ActivityPosts.Failure.ending {
                // An end posted since the listing.
            } catch {
                // Not known to be saved: the next round reads what is there and says it again if it is not.
                continue
            }
            if ask.isEnd { await delete([id]) }
        }
    }

    /// A delete that fails is made again next round, which finds the record still there.
    private func delete(_ ids: Set<RecordID>) async {
        // Apart, so one already gone cannot fail another's.
        for id in ids {
            guard await holds() else { return }
            try? await database.delete([id], within: Self.bound)
        }
    }

    private func fetched(_ watches: [ActivityWatch]) async -> [String: ProgressTracker] {
        await withTaskGroup(of: (String, ProgressTracker?).self) { group in
            for watch in watches {
                // Judged as the phone judges a document's: any writer of the private database can write a request.
                guard let url = ActivityDocument.pollURL(watch.url) else { continue }
                group.addTask { [fetcher, now] in
                    (watch.activity, await fetcher.fetch(url).flatMap { ProgressTracker.read($0, now: now()).tracker })
                }
            }
            var trackers: [String: ProgressTracker] = [:]
            for await (activity, tracker) in group { trackers[activity] = tracker }
            return trackers
        }
    }

    /// The post's document, read as of its posting: an `until` that has come since was good then.
    private static func document(_ post: ActivityPost?) -> ActivityDocument? {
        post.flatMap { post in post.ask.json.map { ActivityDocument.read($0, now: post.postedAt, update: true).document } }
    }

    /// Whether the post is the later word of the two, as one the phone has yet to take always is.
    private static func isNewer(_ post: ActivityPost?, than watch: ActivityWatch) -> Bool {
        post.map { !$0.applied || $0.postedAt >= watch.askedAt } ?? false
    }

    static func until(of watch: ActivityWatch, after post: ActivityPost?) -> Date? {
        (isNewer(post, than: watch) ? document(post)?.until : nil) ?? watch.until
    }

    /// What there is to post for one activity: its end, its card when that says something new, the
    /// wake its `until` asks for, once, or nothing. A source that gave no tracker says nothing, and
    /// leaves the `until` standing.
    static func step(for watch: ActivityWatch, after post: ActivityPost?, tracker: ProgressTracker?, now: Date) -> ActivityPost.Ask? {
        let posted = document(post), newer = isNewer(post, than: watch), until = Self.until(of: watch, after: post)
        if let until, until <= now { return post.map { $0.postedAt >= until } ?? false ? nil : wake }
        guard let tracker else { return nil }
        guard tracker.isRunning else {
            // As the phone ends one itself (`ActivityKeeper.finished`).
            return .end(dismiss: until.map { ToolDates.write($0) }, json: tracker.posted)
        }
        let card = TrackerCard(tracker)
        let postedCard = posted?.tracker.map(TrackerCard.init), written = watch.shown.flatMap(TrackerCard.init(text:))
        if let shown = newer ? postedCard ?? written : written ?? postedCard, card.says(shown) { return nil }
        return tracker.posted.map { .update(json: $0) }
    }
}

extension ActivityPost {
    var isEnd: Bool { ask.isEnd }
}

extension ActivityPost.Ask {
    var isEnd: Bool { if case .end = self { true } else { false } }
}

extension ProgressTracker {
    /// The document that puts this tracker on an activity, cut to what a card draws: the source's
    /// answer may be larger than a document is allowed to be, and holds more of its owner.
    var posted: String? {
        var cut = self
        let focus = min(max(current, 0), steps.count - 1)
        cut.steps = steps.enumerated().map { index, step in
            Step(label: step.label, state: step.state, note: index == focus ? step.note : "", at: nil)
        }
        cut.owner = Owner(session: owner.session)
        cut.phase = ""
        cut.phaseFraction = nil
        cut.phaseEta = nil
        cut.staleAfter = nil
        guard let data = try? Self.encoder.encode(cut),
              var root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        if cut.id.isEmpty { root["id"] = nil }
        guard let document = try? JSONSerialization.data(withJSONObject: ["tracker": root], options: [.sortedKeys, .withoutEscapingSlashes]) else { return nil }
        return String(decoding: document, as: UTF8.self)
    }
}

extension TrackerCard {
    /// As a watch request carries it.
    var text: String? { (try? ActivityPayload.encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } }

    init?(text: String) {
        guard let card = try? ProgressTracker.decoder.decode(TrackerCard.self, from: Data(text.utf8)) else { return nil }
        self = card
    }

    /// The steps' labels were dropped for the system's budget (`ActivityPayload.fit`).
    private var isUnlabelled: Bool { steps.allSatisfy(\.label.isEmpty) }

    /// Whether the two draw the same news. A card whose labels were dropped to fit says what the whole
    /// one does: posted again, it would be cut again. When each was last heard from is not news, and nor is an
    /// estimate a source works out afresh at every answer and moves by seconds.
    func says(_ other: TrackerCard) -> Bool {
        let sameSteps = isUnlabelled || other.isUnlabelled ? steps.map(\.state) == other.steps.map(\.state) : steps == other.steps
        guard sameSteps, title == other.title, current == other.current, note == other.note, state == other.state else { return false }
        switch (eta, other.eta) {
        case (nil, nil): return true
        case (let one?, let two?): return abs(one.timeIntervalSince(two)) < ActivityWatcher.estimate
        default: return false
        }
    }
}
#endif
