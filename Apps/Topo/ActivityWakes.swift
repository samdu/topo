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
/// activity's may have been replaced by a widget's. With no activity here nothing is asked of iCloud.
///
/// A post is run once. Its answer is kept on disk by activity until the record is marked with it, so
/// a mark that did not reach iCloud is tried again at the next wake without the post being run again
/// over what the phone's own mind changed since. A login's end forgets them.
@MainActor
final class ActivityWakes {
    static let shared = ActivityWakes()
    nonisolated static let key = "zone.hexagon.topo.activity-posts"
    /// Each request's bound, and how long a pass goes on starting requests, of the 30 seconds the
    /// system gives a wake: what is left waits for the next one.
    nonisolated static let bound: TimeInterval = 8
    nonisolated static let budget: Duration = .seconds(20)

    private let keeper: ActivityKeeper
    private let login: LoginLife
    private let signedIn: @MainActor () -> Bool
    private let defaults: UserDefaults
    private let now: () -> Date
    private var tools: ToolTable?
    private var database: (any RecordDatabase)?
    private var running: Task<Bool, Never>?
    private var again = false
    private let log = TopoLog(.activity)

    /// An answer kept for a post: its id, and the tool's status and words.
    private struct Kept: Codable {
        var post: String
        var status: Int32
        var text: String
    }

    init(keeper: ActivityKeeper = .shared, login: LoginLife = .shared, defaults: UserDefaults = .standard,
         now: @escaping () -> Date = { Date() }, signedIn: @escaping @MainActor () -> Bool = { LoginCache.standard.isSignedIn }) {
        self.keeper = keeper
        self.login = login
        self.defaults = defaults
        self.now = now
        self.signedIn = signedIn
        login.onEnd { defaults.removeObject(forKey: Self.key) }
    }

    /// `tools`: what a Mac may ask of this phone (`RemoteCallRunner.table`), a post's tool among them.
    func install(tools: ToolTable?, database: any RecordDatabase) {
        self.tools = tools
        self.database = database
    }

    /// One pass at a time; one asked for meanwhile runs after it, since the post it is for may have
    /// been saved since the read. Answers whether a post was applied.
    @discardableResult
    func pass(via: String) async -> Bool {
        if let running {
            again = true
            return await running.value
        }
        let task = Task { @MainActor in
            let deadline = ContinuousClock.now + Self.budget
            var applied = false
            repeat {
                again = false
                if await once(via: via, by: deadline) { applied = true }
            } while again && ContinuousClock.now < deadline
            running = nil
            return applied
        }
        running = task
        return await task.value
    }

    private func once(via: String, by deadline: ContinuousClock.Instant) async -> Bool {
        let epoch = login.epoch
        guard signedIn(), epoch.isCurrent else { return false }
        let ids = keeper.host.running().map(\.id)
        guard !ids.isEmpty else { return false }
        var applied = false
        if let tool = tools?.tool(named: "activity"), let database = database?.answering(within: Self.bound) {
            prune(to: ids)
            for post in (try? await ActivityPosts.waiting(for: ids, in: database)) ?? [] {
                if await apply(post, with: tool, under: epoch, via: via, by: deadline, in: database) { applied = true }
            }
        }
        guard signedIn(), epoch.isCurrent else { return applied }
        await keeper.resume()
        return applied
    }

    /// Runs the post, and any that took its place meanwhile, marking each with the tool's answer.
    private func apply(_ first: ActivityPost, with tool: any Tool, under epoch: LoginLife.Epoch, via: String,
                       by deadline: ContinuousClock.Instant, in database: any RecordDatabase) async -> Bool {
        var post = first, ran = false
        for _ in 0..<4 {
            guard epoch.isCurrent, ContinuousClock.now < deadline else { return ran }
            let answer: Kept
            if let kept = kept[post.activity], kept.post == post.id {
                answer = kept
            } else {
                let arguments = Array(Self.due(post.ask, now: now()).argv(post.activity).dropFirst())
                let reply = await ToolCall.$context.withValue(epoch) { await tool.run(arguments) }
                // Its login ended while it ran: nothing is kept or said of it.
                guard epoch.isCurrent else { return ran }
                ran = true
                answer = Kept(post: post.id, status: reply.status, text: reply.text)
                kept[post.activity] = answer
                log.info("activity \(post.activity) post applied via=\(via) status=\(reply.status)")
            }
            let app = UIApplication.shared.applicationState == .active ? "active" : "background"
            let evidence = "via=\(via) app=\(app) after=\(Int(now().timeIntervalSince(post.postedAt)))s"
            guard let marked = try? await ActivityPosts.mark(post, status: Int64(answer.status), text: answer.text, evidence: evidence,
                                                             in: database), !marked,
                  ContinuousClock.now < deadline,
                  let next = try? await ActivityPosts.waiting(for: [post.activity], in: database).first else { return ran }
            post = next
        }
        return ran
    }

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
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: Self.key) }
    }

    /// Lets go of the answers for activities the system no longer has.
    private func prune(to ids: [String]) {
        let all = kept
        let standing = all.filter { ids.contains($0.key) }
        if standing.count != all.count { kept = standing }
    }
}
