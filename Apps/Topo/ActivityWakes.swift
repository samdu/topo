import Foundation
import TopoAuth
import TopoCore
import TopoTools
import UIKit

/// What Topo does for its Live Activities each time it runs, however briefly: any silent push, the
/// background refresh, the return to the screen. What a hub posted for a running activity
/// (`ActivityPost`) is applied through the phone's own `topo activity`, then an activity past its
/// `until` is ended (`ActivityKeeper.resume`), after the posts since one may have moved it. With no
/// hub the second is all there is, on the refresh.
///
/// Every wake, whichever subscription it names: the system holds only the newest silent push, so an
/// activity's may have been replaced by a widget's. With no activity here, no answer still to
/// mark and no watch request to take back, nothing is asked of iCloud.
///
/// A post is run once. Its answer is kept on disk by activity until the record is marked with it, so
/// a mark that did not reach iCloud is tried again at the next wake, whether or not the activity is
/// still there, without the post being run again over what the phone's own mind changed since. A
/// login's end forgets them.
@MainActor
final class ActivityWakes {
    static let shared = ActivityWakes(watches: .shared)
    nonisolated static let key = "zone.hexagon.topo.activity-posts"
    /// Each request's bound, and how long a pass goes on starting requests, of the 30 seconds the
    /// system gives a wake: what is left waits for the next one.
    nonisolated static let bound: TimeInterval = 8
    nonisolated static let budget: Duration = .seconds(20)

    private let keeper: ActivityKeeper
    private let watches: ActivityWatchRequests?
    private let login: LoginLife
    private let signedIn: @MainActor () -> Bool
    private let defaults: UserDefaults
    private let now: () -> Date
    /// The time the budget is counted in, which runs on while Topo is suspended.
    private let instant: () -> ContinuousClock.Instant
    private var tools: ToolTable?
    private var database: (any RecordDatabase)?
    private var running: Task<Bool, Never>?
    private var again = false
    /// A background refresh asked, and the sources have yet to be fetched for it.
    private var refresh = false
    /// The newest caller's name, and until when a pass starts requests: both the newest wake's, since
    /// a pass suspended half way goes on in a later one.
    private var via = ""
    private var deadline: ContinuousClock.Instant
    private let log = TopoLog(.activity)

    /// An answer kept for a post: its id, and the tool's status and words.
    private struct Kept: Codable {
        var post: String
        var status: Int32
        var text: String
        var evidence: String
    }

    /// `watches`: told at the end of each pass, for an activity the person took off meanwhile, or a
    /// request that did not reach iCloud.
    init(keeper: ActivityKeeper = .shared, watches: ActivityWatchRequests? = nil, login: LoginLife = .shared, defaults: UserDefaults = .standard,
         now: @escaping () -> Date = { Date() }, instant: @escaping () -> ContinuousClock.Instant = { ContinuousClock.now },
         signedIn: @escaping @MainActor () -> Bool = { LoginCache.standard.isSignedIn }) {
        self.keeper = keeper
        self.watches = watches
        self.login = login
        self.defaults = defaults
        self.now = now
        self.instant = instant
        deadline = instant()
        self.signedIn = signedIn
        login.onEnd { defaults.removeObject(forKey: Self.key) }
        watches?.mayAsk = { [weak self] in
            guard let self, running != nil else { return true }
            return has(.seconds(Self.bound))
        }
    }

    /// `tools`: what a Mac may ask of this phone (`RemoteCallRunner.table`), a post's tool among them.
    func install(tools: ToolTable?, database: any RecordDatabase) {
        self.tools = tools
        self.database = database
        keeper.atUntil = { [weak self] in _ = await self?.pass(via: "until") }
    }

    /// One pass at a time; one asked for meanwhile runs after it, since the post it is for may have
    /// been saved since the read. Answers whether a post was applied.
    @discardableResult
    func pass(via: String) async -> Bool {
        self.via = via
        if via == "refresh" { refresh = true }
        deadline = instant() + Self.budget
        if let running {
            again = true
            return await running.value
        }
        let task = Task { @MainActor in
            var applied = false
            repeat {
                again = false
                if await once() { applied = true }
            } while again
            running = nil
            return applied
        }
        running = task
        return await task.value
    }

    private func once() async -> Bool {
        let applied = await posts()
        // Whatever the posts came to, and signed in or not: it judges the login itself.
        await keeper.resume()
        // After the posts, which may have ended one, and only while the budget holds the whole fetch.
        // One it does not hold is left to the next wake.
        if refresh, signedIn(), has(URLTrackerFetcher.deadline) {
            refresh = false
            await keeper.fetchOnce()
        }
        await watches?.sync()
        return applied
    }

    private func has(_ time: Duration) -> Bool { instant() + time <= deadline }

    private func posts() async -> Bool {
        let epoch = login.epoch
        guard signedIn(), epoch.isCurrent, instant() < deadline,
              let tool = tools?.tool(named: "activity"), let database = database?.answering(within: Self.bound) else { return false }
        let ids = Set(keeper.host.running().map(\.id)).union(kept.keys)
        guard !ids.isEmpty, let waiting = try? await ActivityPosts.waiting(for: Array(ids), in: database),
              epoch.isCurrent else { return false }
        // An answer whose post no longer waits is marked, or its record is gone.
        kept = kept.filter { answer in waiting.contains { $0.activity == answer.key } }
        var applied = false
        for post in waiting where await apply(post, with: tool, under: epoch, in: database) { applied = true }
        return applied
    }

    /// Runs the post, and any that took its place meanwhile, marking each with the tool's answer.
    private func apply(_ first: ActivityPost, with tool: any Tool, under epoch: LoginLife.Epoch,
                       in database: any RecordDatabase) async -> Bool {
        var post = first, ran = false
        for _ in 0..<4 {
            guard epoch.isCurrent, instant() < deadline else { return ran }
            let answer: Kept
            if let kept = kept[post.activity], kept.post == post.id {
                answer = kept
            } else {
                let reply = await ToolCall.$context.withValue(epoch) {
                    await ActivityPosting.$current.withValue(true) { await Self.run(Self.due(post.ask, now: now()), for: post.activity, with: tool) }
                }
                // Its login ended while it ran: nothing is kept or said of it.
                guard epoch.isCurrent else { return ran }
                ran = true
                let app = UIApplication.shared.applicationState == .active ? "active" : "background"
                // Bounded: the date is the record's, and any writer's.
                let after = Int(min(max(now().timeIntervalSince(post.postedAt), 0), ActivityPost.life))
                answer = Kept(post: post.id, status: reply.status, text: reply.text, evidence: "via=\(via) app=\(app) after=\(after)s")
                kept[post.activity] = answer
                log.info("activity \(post.activity) post applied via=\(via) status=\(reply.status)")
            }
            guard let marked = try? await ActivityPosts.mark(post, status: Int64(answer.status), text: answer.text, evidence: answer.evidence,
                                                             in: database), epoch.isCurrent else { return ran }
            // The mark is there, or a newer post is: either way this answer is done with.
            kept[post.activity] = nil
            guard !marked, instant() < deadline,
                  let next = try? await ActivityPosts.waiting(for: [post.activity], in: database).first else { return ran }
            post = next
        }
        return ran
    }

    /// Runs the ask. An end whose last document the tool refuses (over the budget beside this
    /// activity's own attributes, or for one ended already) is run again without it: the document may
    /// be a waiting update's that the end was merged over, and the end is what was asked for.
    private static func run(_ ask: ActivityPost.Ask, for activity: String, with tool: any Tool) async -> ToolReply {
        let reply = await tool.run(Array(ask.argv(activity).dropFirst()))
        guard case .end(let dismiss, .some) = ask, reply.status != ToolReply.ok, reply.text.hasPrefix(refusal) else { return reply }
        let bare = await tool.run(Array(ActivityPost.Ask.end(dismiss: dismiss, json: nil).argv(activity).dropFirst()))
        guard bare.status == ToolReply.ok else { return reply }
        return .refused(bare.text + "note: without its last document: " + reply.text.dropFirst(refusal.count))
    }

    /// How the tool's words open when it did nothing.
    private static let refusal = "topo: "

    /// The ask as it stands now: a date that was ahead at the post and has passed since is met at
    /// once, where the tool would refuse it and leave the activity up.
    nonisolated static func due(_ ask: ActivityPost.Ask, now: Date) -> ActivityPost.Ask {
        switch ask {
        case .update(let json):
            guard var root = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any],
                  let until = (root["until"] as? String).flatMap({ ToolDates.read($0)?.date }), until <= now else { return ask }
            root["until"] = nil
            let rest = root.isEmpty ? nil : try? JSONSerialization.data(withJSONObject: root, options: [.sortedKeys, .withoutEscapingSlashes])
            return .end(dismiss: "now", json: rest.map { String(decoding: $0, as: UTF8.self) })
        case .end(let dismiss?, let json):
            guard let date = ToolDates.read(dismiss)?.date, date <= now else { return ask }
            return .end(dismiss: "now", json: json)
        case .end: return ask
        }
    }

    private var kept: [String: Kept] {
        get { defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([String: Kept].self, from: $0) } ?? [:] }
        set { newValue.isEmpty ? defaults.removeObject(forKey: Self.key) : defaults.set(try? JSONEncoder().encode(newValue), forKey: Self.key) }
    }
}
