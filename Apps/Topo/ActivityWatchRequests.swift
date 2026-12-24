import Foundation
import TopoAuth
import TopoCore

/// Keeps the zone's watch requests (`ActivityWatch`) to the polled activities running here, so a hub
/// watches their sources while Topo is suspended.
///
/// `sync` compares what runs with what this phone has written, kept on disk by activity, and saves
/// or deletes the difference; with none it asks nothing of iCloud. The keeper asks for it whenever
/// an activity is kept, polled or ended, and so does every pass (`ActivityWakes`) and a login's end,
/// so a save or a delete that failed is made again at the next of them.
///
/// Under no login nothing is wanted, so a sign-out's own `sync` deletes every request. One is noted
/// on disk before its save begins, so one whose answer never came, or came after the login ended, is
/// deleted too. The note is an activity's id, its `until` and the card written, and never the URL.
@MainActor
final class ActivityWatchRequests {
    static let shared = ActivityWatchRequests()
    nonisolated static let key = "zone.hexagon.topo.activity-watches"
    nonisolated static let bound: TimeInterval = 8

    private let keeper: ActivityKeeper
    private let login: LoginLife
    private let device: DeviceID
    private let defaults: UserDefaults
    private let now: () -> Date
    private let signedIn: @MainActor () -> Bool
    /// Whether a request may start now: a wake's time is the system's, and a pass spends it
    /// (`ActivityWakes`). What is refused waits for the next `sync`.
    var mayAsk: @MainActor () -> Bool = { true }
    private var database: (any ZoneDatabase)?
    private var running: Task<Void, Never>?
    private var again = false

    private struct Written: Codable {
        var until: Date?
        var shown: String?
        var saved: Bool

        /// Whether the request says what `state` does, by what the hub counts as news.
        func says(_ state: ActivityState) -> Bool {
            guard saved, until == state.until else { return false }
            guard let card = state.card else { return shown == nil }
            return shown.flatMap(TrackerCard.init(text:)).map(card.says) ?? false
        }
    }

    init(keeper: ActivityKeeper = .shared, login: LoginLife = .shared, device: DeviceID = DeviceIdentity.current,
         defaults: UserDefaults = .standard, now: @escaping () -> Date = { Date() },
         signedIn: @escaping @MainActor () -> Bool = { LoginCache.standard.isSignedIn }) {
        self.keeper = keeper
        self.login = login
        self.device = device
        self.defaults = defaults
        self.now = now
        self.signedIn = signedIn
        login.onEnd(awaiting: { [weak self] in await self?.sync() })
    }

    func install(database: any ZoneDatabase) {
        self.database = database
        keeper.onMoved = { [weak self] in Task { await self?.sync() } }
    }

    /// One at a time; one asked for meanwhile runs after it, and both return when nothing is left to do.
    func sync() async {
        if let running {
            again = true
            return await running.value
        }
        let task = Task { @MainActor in
            repeat {
                again = false
                await once()
            } while again
            running = nil
        }
        running = task
        await task.value
    }

    /// Each request is bounded, and the first that fails leaves the rest to the next `sync`.
    private func once() async {
        guard let database else { return }
        let epoch = login.epoch
        let wanted = signedIn() && epoch.isCurrent ? keeper.host.running().filter { !$0.ended && $0.attributes.poll != nil } : []
        // One at a time, so one already gone (the hub deletes them too) cannot fail another's.
        for id in Set(written.keys).subtracting(wanted.map(\.id)) {
            guard mayAsk(), (try? await database.delete([ActivityWatch.recordID(for: id)], within: Self.bound)) != nil else { return }
            written[id] = nil
        }
        for record in wanted {
            guard let poll = record.attributes.poll, !(written[record.id]?.says(record.state) ?? false) else { continue }
            guard epoch.isCurrent else { return again = true }
            guard mayAsk() else { return }
            let shown = record.state.card?.text
            written[record.id] = Written(until: record.state.until, shown: shown, saved: false)
            let watch = ActivityWatch(activity: record.id, caller: device, url: poll.absoluteString, until: record.state.until,
                                      shown: shown, started: record.attributes.started, askedAt: now())
            guard (try? await watch.save(in: database.answering(within: Self.bound), mayAsk: { await self.mayAsk() })) != nil else {
                // Its login ended while it was out: it may be there, and is deleted.
                if !epoch.isCurrent { again = true }
                return
            }
            guard epoch.isCurrent else { return again = true }
            written[record.id]?.saved = true
        }
    }

    private var written: [String: Written] {
        get { defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([String: Written].self, from: $0) } ?? [:] }
        set { newValue.isEmpty ? defaults.removeObject(forKey: Self.key) : defaults.set(try? JSONEncoder().encode(newValue), forKey: Self.key) }
    }
}
