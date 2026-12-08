#if os(iOS) || os(watchOS)
@preconcurrency import CloudKit
import Foundation
import TopoCore
import WidgetKit

/// A copy of slots another device saved as `Surface` records, read into this device's group
/// through the same `SurfaceStore` and reader its widgets use, so the extension draws from the
/// group and fetches nothing. The watch follows every record (`WatchSurfaces`); the phone follows
/// the hub's alone, its own slots being its own to write (`PhoneSurfaces`).
///
/// The records are enumerated from the zone's change feed, from the token the last fetch left,
/// and never from a query, whose index updates late and omits records that still exist. A slot
/// leaves the cache only when its removal is confirmed: a deletion in the feed, or a direct fetch
/// that finds no record. A fetch that fails any other way keeps what is cached, since a
/// last-known slot beats a blank face.
@MainActor
final class SurfaceCache {
    /// The feed's token and the CloudKit environment that issued it, kept together as one value:
    /// a build signed for the other environment shares the app's defaults, and is offered no
    /// token but one its own environment gave. With no environment, none is kept.
    static let feedKey = "topo.surfaces.feed"
    /// Where a token was kept with no environment beside it, read by nothing and removed at a fetch.
    static let unnamedTokenKey = "topo.surfaces.token"
    /// The slots whose record the feed listed and a read could not take whole, or whose record
    /// waits on something this device cannot tell or must not overwrite just now.
    static let recheckKey = "topo.surfaces.recheck"
    /// The phone's: the slots it holds from a hub's record, which are the only ones it removes.
    static let followedKey = "topo.surfaces.followed"

    /// Whose records this device keeps.
    enum Following {
        /// The watch's: every record, whoever saved it, at the saver's revision; every slot in
        /// the group is the record's.
        case everyRunner
        /// The phone's: the records a hub saved, the rest of the group being the phone's own.
        case hubs(Hubs)
    }

    /// How the phone tells a hub's record and when it leaves one.
    struct Hubs {
        /// This phone's device id: a record of its own is a slot of its own.
        var me: String
        /// Whether `runner` is a hub, read now (`DeviceDirectory.isHub`); a throw is an answer
        /// not had, and the record is asked for again at the next fetch.
        var isHub: @MainActor (String) async throws -> Bool
        /// Whether the phone owes the slot a write of its own its record does not have yet
        /// (`SurfaceSync.pending`): that write is the newer, so a hub's record there waits.
        var owes: @MainActor (String) -> Bool
        /// Taken as a fetch begins: whether the login it began under still stands, asked before
        /// each write to the group, so nothing read before a sign-out is written after it.
        var login: @MainActor () -> (@MainActor () -> Bool)
    }

    let records: SurfaceRecords
    let store: SurfaceStore
    let defaults: UserDefaults
    let environment: CloudEnvironment?
    let following: Following
    /// What a change in the cache sets going: the timelines reloaded and, on a watch below
    /// watchOS 11, the relevance donated again.
    let changed: @MainActor () -> Void

    init(records: SurfaceRecords, store: SurfaceStore, defaults: UserDefaults = .standard,
         environment: CloudEnvironment? = CloudEnvironment.current, following: Following = .everyRunner,
         changed: @escaping @MainActor () -> Void = SurfaceCache.reloadWidgets) {
        self.records = records
        self.store = store
        self.defaults = defaults
        self.environment = environment
        self.following = following
        self.changed = changed
    }

    /// The slots the phone holds from a hub's record.
    var followed: Set<String> { Set(defaults.stringArray(forKey: Self.followedKey) ?? []) }

    /// A login ended: the group was emptied with it, so the next login reads the feed from the
    /// start and follows nothing it followed before.
    func forget() { Self.forget(defaults) }

    static func forget(_ defaults: UserDefaults) {
        for key in [feedKey, unnamedTokenKey, recheckKey, followedKey] {
            defaults.removeObject(forKey: key)
        }
    }

    /// One read of the feed into the group. Answers false when it could not be read, which keeps
    /// the cache as it was.
    @discardableResult
    func fetch() async -> Bool {
        let standing: @MainActor () -> Bool
        if case .hubs(let hubs) = following { standing = hubs.login() } else { standing = { true } }
        guard standing() else { return false }
        defaults.removeObject(forKey: Self.unnamedTokenKey)
        let token = keptToken()
        let changes: SurfaceRecords.Changes
        var whole = token == nil
        do {
            changes = try await records.changes(since: token)
        } catch RecordChangesError.tokenExpired {
            whole = true
            guard let all = try? await records.changes(since: nil) else { return false }
            changes = all
        } catch {
            return false
        }
        var moved = false
        // Something the feed said that did not reach the group: the token stays where it was,
        // so the next read says it again, since a token past it never would.
        var unconfirmed = false
        var followed = self.followed
        // A record left for now (a runner not yet told, a slot the phone owes), asked for by name
        // at the next fetch, since the token moves past it.
        var waiting: Set<String> = []
        var hubAnswers: [String: Bool] = [:]

        /// Whether the record is one this device keeps: nil when that cannot be told now.
        func follows(_ runner: String) async -> Bool? {
            guard case .hubs(let hubs) = following else { return true }
            if runner == hubs.me { return false }
            if let known = hubAnswers[runner] { return known }
            guard let answer = try? await hubs.isHub(runner) else { return nil }
            hubAnswers[runner] = answer
            return answer
        }
        /// Takes `surface` into the group if it is this device's to keep.
        func take(_ surface: SurfaceRecord) async -> Taken {
            guard case .hubs(let hubs) = following else {
                let outcome = apply(surface)
                note(outcome)
                return outcome == .failed ? .failed : .done
            }
            guard WidgetDocument.isSlot(surface.slot) else { return .done }
            switch await follows(surface.runner) {
            case nil:
                return .waits
            case false?:
                // The phone wrote the slot itself since: its own again. A third runner's record
                // (an earlier phone's leftover, which the primary's sweep clears) changes nothing.
                if surface.runner == hubs.me { followed.remove(surface.slot) }
                return .done
            case true?:
                // A write of the phone's own not yet on the record is the newer one.
                guard standing(), !hubs.owes(surface.slot) else { return .waits }
                let outcome = apply(surface)
                note(outcome)
                guard outcome != .failed else { return .failed }
                followed.insert(surface.slot)
                return .done
            }
        }
        func note(_ outcome: Applied) {
            switch outcome {
            case .changed: moved = true
            case .failed: unconfirmed = true
            case .unchanged: break
            }
        }
        /// The slot's record is gone: the cached slot goes with it, when it is this device's.
        func gone(_ slot: String) {
            guard WidgetDocument.isSlot(slot) else { return }
            switch following {
            case .everyRunner:
                // Judged by what is on disk, not by what reads: a cached document that cannot be
                // read just now is still a slot the deletion has to take away, and one a removal
                // left part of.
                guard holds(slot) else { return }
            case .hubs(let hubs):
                guard followed.contains(slot) else { return }
                guard standing() else { unconfirmed = true; return }
                // The phone wrote the slot since: its write stands, and the slot is its own.
                if hubs.owes(slot) { followed.remove(slot); return }
            }
            do {
                try store.remove(slot: slot)
                followed.remove(slot)
                moved = true
            } catch {
                unconfirmed = true
            }
        }

        for surface in changes.saved {
            if await take(surface) == .waits { waiting.insert(surface.slot) }
        }
        for slot in changes.deleted { gone(slot) }
        // A record the feed listed that this read could not take whole (an asset that did not
        // load) is asked for by name at each fetch until it reads or is gone. The token moves on
        // without it: a record malformed for good would otherwise hold the token for good, and
        // every other slot behind it.
        var recheck = Set(defaults.stringArray(forKey: Self.recheckKey) ?? [])
        recheck.formUnion(changes.unreadable.filter { WidgetDocument.isSlot($0) })
        recheck.subtract(changes.saved.map(\.slot))
        recheck.subtract(changes.deleted)
        for slot in recheck.sorted() {
            switch try? await records.fetch(slot: slot) {
            case .surface(let surface)?:
                if await take(surface) == .done { recheck.remove(slot) }
            case .gone?:
                gone(slot)
                recheck.remove(slot)
            case .unreadable?, nil:
                break
            }
        }
        recheck.formUnion(waiting)
        if whole {
            // A feed read from the start lists what exists; a cached slot it does not list is
            // asked for by name, and goes only when the answer is that no record is there.
            let listed = Set(changes.saved.map(\.slot) + changes.unreadable)
            let cached: [String]
            switch following {
            case .everyRunner: cached = store.slots()
            case .hubs: cached = followed.sorted()
            }
            for slot in cached where !listed.contains(slot) {
                switch try? await records.fetch(slot: slot) {
                case .gone?:
                    gone(slot)
                case .surface(let surface)?:
                    if await take(surface) == .waits { recheck.insert(slot) }
                case .unreadable?:
                    break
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
        guard standing() else { return false }
        defaults.set(recheck.sorted(), forKey: Self.recheckKey)
        if case .hubs = following {
            if followed.isEmpty { defaults.removeObject(forKey: Self.followedKey) } else { defaults.set(followed.sorted(), forKey: Self.followedKey) }
        }
        if !unconfirmed { keep(token: changes.token) }
        if moved { changed() }
        return true
    }

    /// The token kept for this build's environment, or nil. One kept for another environment, or
    /// kept while this build has none to name, is removed before the group is touched: this read
    /// is from the start, and a token from before it would otherwise outlast it should this read
    /// keep none, and be offered back over a group it no longer describes.
    private func keptToken() -> Data? {
        guard let kept = defaults.dictionary(forKey: Self.feedKey) else { return nil }
        guard let environment, kept["environment"] as? String == environment.rawValue else {
            defaults.removeObject(forKey: Self.feedKey)
            return nil
        }
        return kept["token"] as? Data
    }

    private func keep(token: Data) {
        guard let environment else { defaults.removeObject(forKey: Self.feedKey); return }
        defaults.set(["environment": environment.rawValue, "token": token], forKey: Self.feedKey)
    }

    /// Whether any file of `slot` is in the group: its document, its notes or its images.
    private func holds(_ slot: String) -> Bool {
        [store.url(slot: slot), store.notesURL(slot: slot), store.images(slot: slot)]
            .contains { FileManager.default.fileExists(atPath: $0.path) }
    }

    enum Applied {
        case changed, unchanged, failed
    }

    /// What became of a record offered to the group: kept or not this device's (`done`), a write
    /// that failed, which holds the token back, or left for now and asked for by name next time.
    enum Taken {
        case done, failed, waits
    }

    /// Keeps `surface` as the reader keeps it: the saver's judgement is not trusted, this device's
    /// reader judges every field again. A document the reader cannot take at all keeps the slot's
    /// cached one. A write to the group that fails is `failed`, which keeps the feed's token back.
    /// The images the new document names are written before it and the ones it no longer names
    /// taken away after it, so a write failing part-way leaves the cached document with every
    /// image it names; an image kept under the same name may be the newer one until the retry.
    ///
    /// The watch keeps the document at the saver's revision (`keep`), since it mints none and a
    /// cue it records names the phone's. The phone keeps a hub's under a revision of its own
    /// (`write`): the hub's counters are its own, a tap on the phone is judged by the revision
    /// the phone gave, and no revision is given twice to a slot (one at or below the phone's
    /// `_floor` would read as an earlier login's tap).
    private func apply(_ surface: SurfaceRecord) -> Applied {
        guard WidgetDocument.isSlot(surface.slot) else { return .unchanged }
        let reading = WidgetDocument.read(surface.document, from: .store)
        guard reading.readable else { return .unchanged }
        var document = reading.document
        let cached = store.read(slot: surface.slot)?.document
        let mints: Bool
        if case .hubs = following { mints = true } else { mints = false }
        document.revision = mints ? cached?.revision ?? 0 : surface.revision
        let images = surface.images.filter { WidgetDocument.isName($0.key) }
        let sameImages = Set(store.imageNames(slot: surface.slot)) == Set(images.keys)
            && images.allSatisfy { store.imageData(slot: surface.slot, name: $0.key) == $0.value }
        if cached == document, sameImages { return .unchanged }
        do {
            for (name, png) in images.sorted(by: { $0.key < $1.key })
            where store.imageData(slot: surface.slot, name: name) != png {
                try store.writeImage(png, slot: surface.slot, name: name)
            }
            if mints { _ = try store.write(document, slot: surface.slot) } else { try store.keep(document, slot: surface.slot) }
            try store.keepImages(images, slot: surface.slot)
        } catch {
            return .failed
        }
        return .changed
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

    /// The background refresh the system granted: one fetch, and the next asked for.
    func refreshed() async {
        await fetch()
        scheduleRefresh()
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
