#if os(iOS) || os(watchOS)
@preconcurrency import CloudKit
import Foundation
import TopoCore
import WidgetKit

/// A device's copy of the person's slots: every `Surface` record, whoever saved it, read into
/// this device's group through the same `SurfaceStore` and reader its widgets use, so the
/// extension draws from the group and fetches nothing. The watch follows the records alone
/// (`WatchSurfaces`); the phone follows them beside its own writes (`PhoneSurfaces`), and a slot
/// it owes a write the record does not have yet is left as the phone wrote it.
///
/// The records are enumerated from the zone's change feed, from the token the last fetch left,
/// and never from a query, whose index updates late and omits records that still exist. A slot
/// leaves the cache only when its removal is confirmed: a deletion in the feed, or a direct fetch
/// that finds no record, on a read that is not from the start or beside a read from the start that
/// lists another slot. A read from the start that lists none confirms nothing (its token is held
/// back, so the next fetch reads from the start again) unless the copy holds the other CloudKit
/// environment's slots, and a fetch that fails or is cancelled
/// keeps what is cached,
/// since a last-known slot beats a blank face. Each removal is said in the fetch's line with how
/// it was confirmed.
@MainActor
final class SurfaceCache {
    /// The feed's token and the CloudKit environment that issued it, kept together as one value:
    /// a build signed for the other environment shares the app's defaults, and is offered no
    /// token but one its own environment gave. With no environment, none is kept.
    static let feedKey = "topo.surfaces.feed"
    /// Where a token was kept with no environment beside it, read by nothing and removed at a fetch.
    static let unnamedTokenKey = "topo.surfaces.token"
    /// The slots whose record the feed listed and a read could not take whole, or whose record
    /// waits on a write of this device's own not yet saved.
    static let recheckKey = "topo.surfaces.recheck"
    /// The environment whose slots the copy holds, set when a token of another environment is
    /// found and removed when a token is kept, a read from the start lists a slot, or that
    /// environment reads again: until then a read
    /// from the start in another environment that lists no slot still confirms their removal by
    /// name, while one in the environment named here is over its own slots.
    static let switchedKey = "topo.surfaces.switched"
    /// The slots `relisted` was last called for, taken away while a fetch may change the copy: a
    /// fetch the process did not live to end, or a slot kept by a build that never called it,
    /// leaves the next fetch that reads the feed to call it.
    static let listedKey = "topo.surfaces.listed"
    /// An earlier build's list of the slots the phone followed from a hub, removed at a sign-out.
    static let followedKey = "topo.surfaces.followed"

    /// How a device that writes slots too follows the records: the phone's. The watch writes none.
    struct Writer {
        /// This device's id: a record it saved whose document is its copy's is its own write come
        /// back (`SurfaceStore.keep(record:me:counting:)`).
        var me: String
        /// Whether the device owes the slot a write its record does not have yet
        /// (`SurfaceSync.pending`): the record is older than what the device holds, so the slot
        /// is left as it is and asked for by name at the next fetch.
        var owes: @MainActor (String) -> Bool
        /// The slot's mark (`SurfaceWrites.mark`), sampled before each read: a record read before
        /// the mark moved may be older than a write of this device's own, which a save that landed
        /// since no longer shows as owed, so the slot is left as it is and asked for again.
        var mark: @MainActor (String) -> Int
        /// Every slot's mark, sampled before a read of the feed.
        var marks: @MainActor () -> [String: Int]
        /// Taken as a fetch begins: whether the login it began under still stands, asked before
        /// each write to the group, so nothing read before a sign-out is written after it.
        var login: @MainActor () -> (@MainActor () -> Bool)
    }

    let records: SurfaceRecords
    let store: SurfaceStore
    let defaults: UserDefaults
    let environment: CloudEnvironment?
    /// Nil on the watch, which writes no slot.
    let writer: Writer?
    /// What a change in the cache sets going: the timelines reloaded and, on a watch below
    /// watchOS 11, the relevance donated again.
    let changed: @MainActor () -> Void
    /// Called at the end of a fetch that read the feed, when the copy's slot names are not the
    /// ones it was last called for: the watch invalidates its complication picker's list there
    /// (`WatchSurfaces`). Nil on the phone, where that call does nothing. It has no default, so
    /// no caller leaves it out unsaid.
    let relisted: (@MainActor () -> Void)?

    init(records: SurfaceRecords, store: SurfaceStore, defaults: UserDefaults = .standard,
         environment: CloudEnvironment? = CloudEnvironment.current, writer: Writer? = nil,
         changed: @escaping @MainActor () -> Void = SurfaceCache.reloadWidgets,
         relisted: (@MainActor () -> Void)?) {
        self.records = records
        self.store = store
        self.defaults = defaults
        self.environment = environment
        self.writer = writer
        self.changed = changed
        self.relisted = relisted
    }

    /// A login ended: the group was emptied with it, so the next login reads the feed from the
    /// start.
    func forget() { Self.forget(defaults) }

    static func forget(_ defaults: UserDefaults) {
        for key in [feedKey, unnamedTokenKey, recheckKey, switchedKey, followedKey] {
            defaults.removeObject(forKey: key)
        }
    }

    /// One read of the feed into the group. Answers false when it could not be read, which keeps
    /// the cache as it was.
    @discardableResult
    func fetch() async -> Bool {
        let standing = writer?.login() ?? { true }
        guard standing() else { return false }
        defaults.removeObject(forKey: Self.unnamedTokenKey)
        let (token, switched) = keptToken()
        // Sampled before the feed is read, so a write of this device's own made or landed while
        // the read was out leaves its slot to the next fetch.
        let before = writer?.marks() ?? [:]
        let changes: SurfaceRecords.Changes
        var whole = token == nil
        do {
            changes = try await records.changes(since: token)
        } catch RecordChangesError.tokenExpired {
            whole = true
            do {
                changes = try await records.changes(since: nil)
            } catch {
                say(standing() ? "surfaces: the feed could not be read from the start (\(CloudLog.describe(error))); the copy kept" : Self.signedOut)
                return false
            }
        } catch {
            say(standing() ? "surfaces: the feed could not be read (\(CloudLog.describe(error))); the copy kept" : Self.signedOut)
            return false
        }
        // What this fetch did with each slot it considered, in order, each said as it was decided
        // and the whole said in one line at the fetch's end.
        var outcomes: [String] = []
        var moved = false
        // Something the feed said that did not reach the group: the token stays where it was,
        // so the next read says it again, since a token past it never would.
        var unconfirmed = false
        // A record left for now (a slot this device owes a write), asked for by name at the next
        // fetch, since the token moves past it.
        var waiting: Set<String> = []

        /// Whether the slot is left as this device holds it: it owes the slot a write the record
        /// does not have yet, or did something to the slot since `marks` were sampled, before the
        /// read, so the read may be older than what the device holds.
        /// Answers why it is left, or nil when it is not.
        func deferral(_ slot: String, _ marks: [String: Int]) -> String? {
            guard let writer else { return nil }
            if writer.owes(slot) { return "left: this device owes it a write" }
            if writer.mark(slot) != marks[slot, default: 0] { return "left: this device wrote it since the read" }
            return nil
        }
        /// The slot's record read by name, or nil when it could not be asked, which is said.
        func fetched(_ slot: String) async -> ByName? {
            do {
                switch try await records.read(slot: slot) {
                case .live(let surface, _): return .surface(surface)
                case .unreadable: return .unreadable
                case .cleared: return .cleared
                case .none: return .absent
                }
            } catch {
                outcomes.append("\(slot) not read by name (\(CloudLog.describe(error)))")
                return nil
            }
        }
        /// The slot's mark now, sampled before a read of it by name.
        func marked(_ slot: String) -> [String: Int] { writer.map { [slot: $0.mark(slot)] } ?? [:] }
        /// Takes `surface` into the group.
        func take(_ surface: SurfaceRecord, _ marks: [String: Int]) -> Taken {
            guard WidgetDocument.isSlot(surface.slot) else { return .done }
            // Asked with nothing awaited between them and the write, so a write of this device's
            // own, or a sign-out, made on the main actor lands either before or after.
            if let why = deferral(surface.slot, marks) {
                outcomes.append("\(surface.slot) at \(surface.revision) \(why)")
                return .waits
            }
            guard standing() else { unconfirmed = true; return .done }
            let outcome = store.keep(record: surface, me: writer?.me, counting: writer != nil)
            switch outcome {
            case .changed: moved = true; outcomes.append("\(surface.slot) at \(surface.revision) taken")
            case .failed: unconfirmed = true; outcomes.append("\(surface.slot) at \(surface.revision) not written to this copy")
            case .unchanged: outcomes.append("\(surface.slot) at \(surface.revision) as this copy holds it")
            case .refused: outcomes.append("\(surface.slot) at \(surface.revision) refused by this device's reader; the copy left as it was")
            }
            return outcome == .failed ? .failed : .done
        }
        /// The slot's record is gone: the cached slot goes with it. `cause` is how the removal was
        /// confirmed, said with it.
        func gone(_ slot: String, _ marks: [String: Int], _ cause: String) -> Taken {
            guard WidgetDocument.isSlot(slot) else { return .done }
            // Judged by what is on disk, not by what reads: a cached document that cannot be
            // read just now is still a slot the deletion has to take away, and one a removal
            // left part of.
            guard holds(slot) else { return .done }
            if let why = deferral(slot, marks) {
                outcomes.append("\(slot) gone from the records, \(why)")
                return .waits
            }
            guard standing() else { unconfirmed = true; return .done }
            do {
                try store.remove(slot: slot)
                moved = true
                outcomes.append("\(slot) removed: \(cause)")
                return .done
            } catch {
                unconfirmed = true
                outcomes.append("\(slot) gone from the records, not removed from this copy (\(CloudLog.code(error)))")
                return .failed
            }
        }

        let told = defaults.stringArray(forKey: Self.listedKey)
        if relisted != nil { defaults.removeObject(forKey: Self.listedKey) }
        for surface in changes.saved {
            if take(surface, before) == .waits { waiting.insert(surface.slot) }
        }
        for slot in changes.deleted where gone(slot, before, "cleared or deleted in the feed") == .waits { waiting.insert(slot) }
        // A read from the start that lists no slot at all confirms no removal, unless the copy
        // still holds the other environment's slots (`switchedKey`): a slot is cleared with a tombstone, which any read from the start lists, so
        // a feed that lists none is a store that holds none of the person's slots (one answering
        // for another environment, a zone reset) or an answer that came back empty. Each cached
        // slot is still asked for by name: taken when its record is there, removed when that
        // record is a tombstone, and kept when there is no record at all; and the token is held
        // back, so every fetch reads from the start until one lists a slot, when the usual
        // confirmation decides what is still the person's. That holds for an empty copy too (one
        // emptied at a login's end, say), so an empty answer never leaves a token behind it that
        // would keep the copy empty until a slot is next written; a person with no slot at all
        // so reads an empty feed from the start at each fetch.
        // A read from the start here that lists a slot has heard this environment's own: the copy
        // is no longer the other's alone, so the mark goes whether or not this read's token is kept.
        if whole, !(changes.saved.isEmpty && changes.unreadable.isEmpty && changes.deleted.isEmpty) {
            defaults.removeObject(forKey: Self.switchedKey)
        }
        let emptyStart = whole && !switched
            && changes.saved.isEmpty && changes.unreadable.isEmpty && changes.deleted.isEmpty
        if emptyStart {
            unconfirmed = true
            let held = store.slots().count
            outcomes.append(held == 0 ? "the feed from the start listed no slot"
                : "the feed from the start listed no slot; the \(held) slots this copy held asked for by name")
        }
        // A record the feed listed that this read could not take whole (an asset that did not
        // load) is asked for by name at each fetch until it reads or is gone. The token moves on
        // without it: a record malformed for good would otherwise hold the token for good, and
        // every other slot behind it.
        var recheck = Set(defaults.stringArray(forKey: Self.recheckKey) ?? [])
        recheck.formUnion(changes.unreadable.filter { WidgetDocument.isSlot($0) })
        recheck.subtract(changes.saved.map(\.slot))
        recheck.subtract(changes.deleted)
        for slot in recheck.sorted() {
            let marks = marked(slot)
            switch await fetched(slot) {
            case .surface(let surface)?:
                if take(surface, marks) == .done { recheck.remove(slot) }
            case .cleared?:
                if gone(slot, marks, "a tombstone by name") != .waits { recheck.remove(slot) }
            case .absent? where emptyStart:
                outcomes.append("\(slot) no record by name, kept beside a read from the start that listed none")
            case .absent?:
                if gone(slot, marks, "no record by name") != .waits { recheck.remove(slot) }
            case .unreadable?:
                outcomes.append("\(slot) unreadable by name")
            case nil:
                break
            }
        }
        recheck.formUnion(waiting)
        if whole {
            // A feed read from the start lists what exists; a cached slot it does not list is
            // asked for by name, and goes when that answer is a tombstone, or no record at all
            // beside a feed that listed something.
            let listed = Set(changes.saved.map(\.slot) + changes.unreadable)
            for slot in store.slots() where !listed.contains(slot) {
                let marks = marked(slot)
                switch await fetched(slot) {
                case .cleared?:
                    if gone(slot, marks, "a tombstone by name") == .waits { recheck.insert(slot) }
                case .absent? where emptyStart:
                    outcomes.append("\(slot) no record by name, kept beside a read from the start that listed none")
                case .absent?:
                    if gone(slot, marks, "not in the feed from the start and no record by name") == .waits { recheck.insert(slot) }
                case .surface(let surface)?:
                    if take(surface, marks) == .waits { recheck.insert(slot) }
                case .unreadable?:
                    outcomes.append("\(slot) unreadable by name")
                case nil:
                    // Not asked and answered: kept, and the feed is read from the start again
                    // next time, since a token saved now would never list this slot again and a
                    // record deleted meanwhile would stay on the face.
                    unconfirmed = true
                }
            }
        }
        // A sign-out while this read was out emptied the group and what is kept of it; nothing
        // read before it is kept after.
        guard standing() else {
            say(Self.signedOut)
            return false
        }
        defaults.set(recheck.sorted(), forKey: Self.recheckKey)
        say("surfaces: fetched \(whole ? "from the start" : "since the last"): "
            + (outcomes.isEmpty ? "nothing new" : outcomes.joined(separator: "; "))
            + (recheck.isEmpty ? "" : "; asked for by name next time: " + recheck.sorted().joined(separator: ", "))
            + (unconfirmed ? "; the token kept back" : ""))
        if !unconfirmed { keep(token: changes.token) }
        if moved { changed() }
        relist(from: told)
        return true
    }

    /// Calls `relisted` when the copy's slots are not `listed`, and keeps them as the ones it was
    /// called for once it has been.
    private func relist(from listed: [String]?) {
        guard let relisted else { return }
        let slots = store.slots()
        if listed != slots { relisted() }
        defaults.set(slots, forKey: Self.listedKey)
    }

    /// The token kept for this build's environment, or nil. One kept for another environment, or
    /// kept while this build has none to name, is removed before the group is touched: this read
    /// is from the start, and a token from before it would otherwise outlast it should this read
    /// keep none, and be offered back over a group it no longer describes.
    /// `switched` says the copy still holds another environment's slots (`switchedKey`).
    private func keptToken() -> (token: Data?, switched: Bool) {
        if let kept = defaults.dictionary(forKey: Self.feedKey) {
            if let environment, kept["environment"] as? String == environment.rawValue {
                return (kept["token"] as? Data, false)
            }
            defaults.removeObject(forKey: Self.feedKey)
            if environment != nil, let other = kept["environment"] as? String {
                defaults.set(other, forKey: Self.switchedKey)
            }
        }
        guard let holder = defaults.string(forKey: Self.switchedKey) else { return (nil, false) }
        guard let environment, holder != environment.rawValue else {
            if environment != nil { defaults.removeObject(forKey: Self.switchedKey) }
            return (nil, false)
        }
        return (nil, true)
    }

    private func keep(token: Data) {
        guard let environment else { defaults.removeObject(forKey: Self.feedKey); return }
        defaults.set(["environment": environment.rawValue, "token": token], forKey: Self.feedKey)
        defaults.removeObject(forKey: Self.switchedKey)
    }

    /// Whether any file of `slot` is in the group: its document, its notes or its images.
    private func holds(_ slot: String) -> Bool {
        [store.url(slot: slot), store.notesURL(slot: slot), store.images(slot: slot)]
            .contains { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// A slot's record as a read by name found it: a tombstone (`cleared`) confirms a removal
    /// whatever else the fetch read; no record at all (`absent`) confirms one only beside a feed
    /// that listed something.
    enum ByName {
        case surface(SurfaceRecord), unreadable, cleared, absent
    }

    /// What became of a record offered to the group: kept or left (`done`), a write that failed,
    /// which holds the token back, or left for now and asked for by name next time.
    enum Taken {
        case done, failed, waits
    }

    /// The `cloud` category, where each fetch says what it did: slot names and revisions alone,
    /// never what a slot holds.
    static let log = TopoLog(.cloud)
    static let signedOut = "surfaces: a fetch ended by a sign-out while it read; nothing kept"

    /// The line the last fetch said in the `cloud` log, that one alone.
    private(set) var said = ""

    private func say(_ line: String) {
        said = line
        Self.log.notice(line)
    }

    static func reloadWidgets() {
        #if os(watchOS)
        WidgetCenter.shared.reloadAllTimelines()
        if #available(watchOS 11, *) {
            WidgetCenter.shared.invalidateRelevance(ofKind: SurfaceStore.kind)
        } else {
            Task { await WatchRelevance.donate() }
        }
        #else
        WidgetCenter.shared.reloadTimelines(ofKind: SurfaceStore.kind)
        #endif
    }
}

/// When a follower fetches: when the app comes to the front, on the `Surface` push, and on a
/// background refresh it asks for 30 minutes on — and at no other time, since a device that polls
/// on its own is a battery flattened for a slot that changes a few times a day. Fetches are
/// single-flight: a push landing while one runs asks for one more after it, not a second at once.
@MainActor
final class SurfaceFetches {
    static let refreshInterval: TimeInterval = 30 * 60

    private let fetchBody: @MainActor () async -> Void
    private let schedule: @MainActor (Date) -> Void
    private let now: @MainActor () -> Date
    private var running: Task<Void, Never>?
    private var again = false

    init(fetch: @escaping @MainActor () async -> Void, schedule: @escaping @MainActor (Date) -> Void,
         now: @escaping @MainActor () -> Date = { Date() }) {
        self.fetchBody = fetch
        self.schedule = schedule
        self.now = now
    }

    /// The app open, on its refresh, or come to the front.
    func opened() async { await fetch() }

    /// The `Surface` subscription's push.
    func pushed() async { await fetch() }

    /// The background refresh the system granted: the next asked for, then one fetch. The next is
    /// asked for first, since the few seconds the system gives may end with the fetch still out,
    /// and nothing else would ask until the app is next opened.
    func refreshed() async {
        scheduleRefresh()
        await fetch()
    }

    func scheduleRefresh() {
        schedule(now().addingTimeInterval(Self.refreshInterval))
    }

    private func fetch() async {
        if let running {
            again = true
            await running.value
            return
        }
        // `running` is let go in the same turn as the loop's last look at `again`, so a fetch asked
        // for after that look starts its own rather than waiting on one that has ended.
        let task = Task { @MainActor in
            repeat {
                again = false
                await fetchBody()
            } while again
            running = nil
        }
        running = task
        await task.value
    }
}

/// The push that says a `Surface` record was saved or deleted. Like `TurnPush` it carries
/// nothing: the follower reads the feed as it does on any fetch, so a push dropped, doubled or
/// forged costs a read and puts nothing on the face. The predicate is `updated` after 1970, which
/// every surface satisfies, on a queryable field rather than the record name's index, which the
/// development schema never builds. One subscription per Apple ID, whichever device saved it
/// first; the watch and the phone both register it, and both are woken by it.
enum SurfacePush {
    static let subscriptionID = "surface-changes"

    static func subscription() -> CKQuerySubscription {
        let subscription = CKQuerySubscription(
            recordType: SurfaceRecord.type,
            predicate: NSPredicate(format: "updated > %@", Date(timeIntervalSince1970: 0) as NSDate),
            subscriptionID: subscriptionID,
            options: [.firesOnRecordCreation, .firesOnRecordUpdate, .firesOnRecordDeletion])
        subscription.zoneID = TopoCloudKit.zoneID
        let info = CKSubscription.NotificationInfo()
        info.shouldSendContentAvailable = true
        subscription.notificationInfo = info
        return subscription
    }

    /// Registers the subscription unless this Apple ID already has it. A failure is the caller's
    /// to swallow: without the push the follower still fetches when opened and on its refresh.
    static func ensureSubscription() async throws {
        let database = CKContainer(identifier: TopoCloudKit.containerIdentifier).privateCloudDatabase
        do {
            _ = try await database.subscription(for: subscriptionID)
            return
        } catch let error as CKError where error.code == .unknownItem {
            // Not there yet, which is the only error worth continuing past.
        }
        _ = try await database.modifySubscriptions(saving: [subscription()], deleting: [])
    }

    static func isOurs(_ userInfo: [AnyHashable: Any]) -> Bool {
        guard let notification = CKNotification(fromRemoteNotificationDictionary: userInfo) else { return false }
        return notification.subscriptionID == subscriptionID
    }
}
#endif
