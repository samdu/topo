import TopoCore
import TopoCoreTesting
import XCTest

@testable import TopoWatch

/// The zone as the watch sees it: the in-memory database, with the feed able to leave a slot out
/// (as an index would) and every read able to fail (as a watch off the network does).
actor Zone: ZoneDatabase, ForwardingDatabase {
    let wrapped: InMemoryRecordDatabase
    nonisolated var base: any RecordDatabase { wrapped }
    private var omitted: Set<String> = []
    private var feedFails = false
    private var garbled: Set<String> = []
    private var fetchFails = false
    private var onFetch: (@MainActor @Sendable () -> Void)?
    /// The tokens the feed was asked from, in order.
    private(set) var asked: [Data?] = []

    init(_ wrapped: InMemoryRecordDatabase) { self.wrapped = wrapped }

    func omit(_ slots: Set<String>) { omitted = slots }
    /// `body` is run at each read by name, before it answers.
    func whenFetching(_ body: @escaping @MainActor @Sendable () -> Void) { onFetch = body }
    func fail(feed: Bool, fetch: Bool) { feedFails = feed; fetchFails = fetch }
    /// The next feed read hands these slots' records without their images, as a read whose
    /// assets did not load does.
    func garble(_ slots: Set<String>) { garbled = slots }

    private static let offline = RecordDatabaseError.unavailable(underlying: URLError(.notConnectedToInternet))

    func fetch(_ ids: [RecordID], through base: any RecordDatabase) async throws -> [RecordID: Record] {
        await onFetch?()
        if fetchFails { throw Self.offline }
        return try await base.fetch(ids)
    }
    func delete(_ ids: [RecordID]) async throws { try await wrapped.delete(ids) }
    func changes(ofType type: String, since token: Data?) async throws -> RecordChanges {
        asked.append(token)
        if feedFails { throw Self.offline }
        var changes = try await wrapped.changes(ofType: type, since: token)
        changes.changed.removeAll { SurfaceRecord.slot(of: $0.id).map(omitted.contains) ?? false }
        for index in changes.changed.indices where SurfaceRecord.slot(of: changes.changed[index].id).map(garbled.contains) ?? false {
            changes.changed[index].fields["images"] = nil
        }
        garbled = []
        return changes
    }
}

/// Review Focus 1 and 3: the watch drops a slot only when its removal is confirmed, keeps what it
/// has through any other failure, and judges every record with its own reader.
@MainActor
final class WatchSurfaceCacheTests: XCTestCase {
    private var folder: URL!
    private var store: SurfaceStore!
    private var database: InMemoryRecordDatabase!
    private var zone: Zone!
    private var cache: WatchSurfaceCache!
    private var defaults: UserDefaults!
    private var reloads = 0
    /// The slots the copy held each time the picker was told to ask again.
    private var listings: [[String]] = []

    static func document(_ words: String) -> String {
        #"{"version": 1, "families": {"default": {"kind": "text", "text": "\#(words)"}}}"#
    }

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("watch-\(UUID().uuidString)")
        store = SurfaceStore(folder: folder)
        database = InMemoryRecordDatabase()
        zone = Zone(database)
        defaults = UserDefaults(suiteName: "topo.watch.tests.\(UUID().uuidString)")!
        reloads = 0
        listings = []
        cache = cache(in: .development, over: zone)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// The phone's save, as `SurfaceSync` makes it.
    private func phoneSets(_ slot: String, _ text: String, revision: Int, images: [String: Data] = [:]) async throws {
        let surface = SurfaceRecord(slot: slot, document: text, revision: revision, updated: Date(), runner: "phone-1", images: images)
        let records = SurfaceRecords(database: database)
        try await records.save(surface, over: records.read(slot: slot))
    }

    private func phoneClears(_ slot: String) async throws {
        let records = SurfaceRecords(database: database)
        try await records.clear(slot: slot, runner: "phone-1", at: Date(), over: records.read(slot: slot))
    }

    /// The slots are the person's, not the phone's: the watch keeps whatever device wrote each
    /// slot last, the hub's and a phone's alike, at the record's revision, and a tombstone any
    /// device left takes the slot away.
    func testEveryDevicesWriteIsKept() async throws {
        try await phoneSets("weather", Self.document("rain"), revision: 1)
        await cache.fetch()
        let records = SurfaceRecords(database: database)
        let hub = SurfaceRecord(slot: "weather", document: Self.document("sun"), revision: 2, updated: Date(), runner: "mac-hub")
        try await records.save(hub, over: records.read(slot: "weather"))
        await cache.fetch()
        XCTAssertEqual(store.read(slot: "weather")?.document.revision, 2)
        var expected = WidgetDocument.read(Self.document("sun"), from: .store).document
        expected.revision = 2
        XCTAssertEqual(store.read(slot: "weather")?.document, expected, "the hub's write was not kept")
        try await phoneSets("weather", Self.document("snow"), revision: 3)
        await cache.fetch()
        XCTAssertEqual(store.read(slot: "weather")?.document.revision, 3)
        try await records.clear(slot: "weather", runner: "mac-hub", at: Date(), over: records.read(slot: "weather"))
        await cache.fetch()
        XCTAssertEqual(store.slots(), [])
    }

    /// The cache over another zone, as a build signed for the other environment sees it: the same
    /// group and defaults, another server.
    private func cache(in environment: CloudEnvironment?, over zone: Zone) -> WatchSurfaceCache {
        WatchSurfaceCache(records: SurfaceRecords(database: zone), store: store, defaults: defaults,
                          environment: environment, changed: { [unowned self] in reloads += 1 },
                          relisted: { [unowned self] in listings.append(store.slots()) })
    }

    /// A token is the server's: a TestFlight build installed over a debug one shares the defaults
    /// and the group, and a debug build installed back over it again. Each install reads the feed
    /// from the start, since the token kept is the other environment's, and the face ends on its
    /// own environment's slots.
    func testEachInstallOverTheOtherEnvironmentReadsFromTheStart() async throws {
        let productionDatabase = InMemoryRecordDatabase()
        let production = Zone(productionDatabase)
        try await phoneSets("weather", Self.document("rain"), revision: 3)
        let lamp = SurfaceRecord(slot: "lamp", document: Self.document("on"), revision: 1, updated: Date(), runner: "phone-1", images: [:])
        let records = SurfaceRecords(database: productionDatabase)
        try await records.save(lamp, over: records.read(slot: "lamp"))

        await cache.fetch()
        XCTAssertEqual(store.slots(), ["weather"])
        await cache(in: .production, over: production).fetch()
        XCTAssertEqual(store.slots(), ["lamp"])
        await cache.fetch()
        XCTAssertEqual(store.slots(), ["weather"], "development read on from a token past what the group holds")
        let asked = await zone.asked, askedProduction = await production.asked
        XCTAssertEqual(asked, [nil, nil], "development was offered a token after production's install")
        XCTAssertEqual(askedProduction, [nil], "production was offered development's token")
    }

    /// The other environment's install over a zone that holds no slot: the copy is the first
    /// environment's, so the empty read confirms each slot's removal by name.
    func testAnInstallOverTheOtherEnvironmentsEmptyZoneEndsTheOthersSlots() async throws {
        let production = Zone(InMemoryRecordDatabase())
        try await phoneSets("weather", Self.document("rain"), revision: 3)
        await cache.fetch()
        XCTAssertEqual(store.slots(), ["weather"])
        await cache(in: .production, over: production).fetch()
        XCTAssertEqual(store.slots(), [], "development's slot stayed on production's face")
    }

    /// The same install whose first read fails: the copy is still the first environment's at the
    /// next read, which removes its slots by name.
    func testAnInstallOverTheOtherEnvironmentsEmptyZoneEndsTheOthersSlotsAfterAFailedRead() async throws {
        let production = Zone(InMemoryRecordDatabase())
        try await phoneSets("weather", Self.document("rain"), revision: 3)
        await cache.fetch()
        await production.fail(feed: true, fetch: false)
        await cache(in: .production, over: production).fetch()
        XCTAssertEqual(store.slots(), ["weather"])
        await production.fail(feed: false, fetch: false)
        await cache(in: .production, over: production).fetch()
        XCTAssertEqual(store.slots(), [], "development's slot stayed on production's face after a failed read")
        XCTAssertNil(defaults.object(forKey: WatchSurfaceCache.switchedKey))
    }

    /// The first environment installed again before the other kept a token: the copy is its own,
    /// so a read from the start there that lists no slot keeps it.
    func testTheFirstEnvironmentBackBeforeTheOtherKeptATokenKeepsItsOwnSlots() async throws {
        let production = Zone(InMemoryRecordDatabase())
        try await phoneSets("weather", Self.document("rain"), revision: 3)
        await cache.fetch()
        await production.fail(feed: true, fetch: false)
        await cache(in: .production, over: production).fetch()
        XCTAssertEqual(defaults.string(forKey: WatchSurfaceCache.switchedKey), "development")
        try await database.delete([SurfaceRecord.id(slot: "weather")])
        await cache.fetch()
        XCTAssertEqual(store.slots(), ["weather"], "development's own slot went at an empty read: \(cache.said)")
        XCTAssertNil(defaults.string(forKey: WatchSurfaceCache.switchedKey))
    }

    /// The other environment's first read lists its own slot but keeps no token (a fetch by name
    /// failed): the copy holds that environment's slot now, so its next read from the start that
    /// lists none keeps it.
    func testAReadThatListedTheOtherEnvironmentsSlotEndsTheMarkThoughItKeptNoToken() async throws {
        let productionDatabase = InMemoryRecordDatabase()
        let production = Zone(productionDatabase)
        try await phoneSets("weather", Self.document("rain"), revision: 3)
        await cache.fetch()
        let lamp = SurfaceRecord(slot: "lamp", document: Self.document("on"), revision: 1, updated: Date(), runner: "phone-1", images: [:])
        let records = SurfaceRecords(database: productionDatabase)
        try await records.save(lamp, over: records.read(slot: "lamp"))
        await production.fail(feed: false, fetch: true)
        await cache(in: .production, over: production).fetch()
        XCTAssertEqual(store.slots(), ["lamp", "weather"])
        XCTAssertNil(defaults.string(forKey: WatchSurfaceCache.switchedKey))
        try await productionDatabase.delete([SurfaceRecord.id(slot: "lamp")])
        await production.fail(feed: false, fetch: false)
        await cache(in: .production, over: production).fetch()
        XCTAssertTrue(store.slots().contains("lamp"), "production's own slot went at an empty read")
    }

    /// The other environment's install whose read keeps no token (a fetch by name that failed)
    /// still ends the first environment's token, since its read changed the group.
    func testAnInstallWhoseReadKeepsNoTokenStillEndsTheOthers() async throws {
        let productionDatabase = InMemoryRecordDatabase()
        let production = Zone(productionDatabase)
        try await phoneSets("weather", Self.document("rain"), revision: 3)
        let lamp = SurfaceRecord(slot: "lamp", document: Self.document("on"), revision: 1, updated: Date(), runner: "phone-1", images: [:])
        let records = SurfaceRecords(database: productionDatabase)
        try await records.save(lamp, over: records.read(slot: "lamp"))

        await cache.fetch()
        await production.fail(feed: false, fetch: true)
        await cache(in: .production, over: production).fetch()
        XCTAssertNil(defaults.object(forKey: WatchSurfaceCache.feedKey), "development's token outlived production's read")
        await cache.fetch()
        let asked = await zone.asked
        XCTAssertEqual(asked, [nil, nil])
        XCTAssertEqual(store.slots(), ["weather"], "production's slot stayed on development's face")
    }

    /// A token kept with no environment beside it is offered to neither, and goes.
    func testATokenKeptUnderNoEnvironmentIsNotOffered() async throws {
        try await phoneSets("weather", Self.document("rain"), revision: 3)
        await cache.fetch()
        let token = try XCTUnwrap(defaults.dictionary(forKey: WatchSurfaceCache.feedKey)?["token"] as? Data)
        defaults.removeObject(forKey: WatchSurfaceCache.feedKey)
        defaults.set(token, forKey: WatchSurfaceCache.unnamedTokenKey)
        await cache.fetch()
        let asked = await zone.asked
        XCTAssertEqual(asked, [nil, nil])
        XCTAssertNil(defaults.data(forKey: WatchSurfaceCache.unnamedTokenKey))
    }

    /// With no environment to name, the feed is read from the start every time and no token kept.
    func testNoEnvironmentKeepsNoToken() async throws {
        try await phoneSets("weather", Self.document("rain"), revision: 3)
        let cache = cache(in: nil, over: zone)
        await cache.fetch()
        await cache.fetch()
        let asked = await zone.asked
        XCTAssertEqual(asked, [nil, nil])
        XCTAssertEqual(store.slots(), ["weather"])
        XCTAssertNil(defaults.object(forKey: WatchSurfaceCache.feedKey))
    }

    func testEmptyCacheListsFromTheFeed() async throws {
        try await phoneSets("weather", Self.document("rain"), revision: 3, images: ["sky": Data([0x89, 1])])
        try await phoneSets("lamp", Self.document("on"), revision: 5)
        let read = await cache.fetch()
        XCTAssertTrue(read)
        XCTAssertEqual(store.slots(), ["lamp", "weather"])
        XCTAssertEqual(store.read(slot: "weather")?.document.revision, 3, "the watch minted a revision of its own")
        XCTAssertEqual(store.read(slot: "lamp")?.document.revision, 5)
        XCTAssertEqual(store.imageData(slot: "weather", name: "sky"), Data([0x89, 1]))
        XCTAssertEqual(reloads, 1)

        // The next fetch reads only what moved since: nothing, and no reload.
        await cache.fetch()
        XCTAssertEqual(reloads, 1)
    }

    /// The complication picker lists the slots, so it is told when a slot arrives or goes, once the copy holds the change, and not when a slot it lists is
    /// written anew.
    func testThePickerIsToldWhenTheSlotsChange() async throws {
        try await phoneSets("weather", Self.document("rain"), revision: 1)
        await cache.fetch()
        XCTAssertEqual(listings, [["weather"]])
        try await phoneSets("weather", Self.document("sun"), revision: 2)
        await cache.fetch()
        await cache.fetch()
        XCTAssertEqual(reloads, 2)
        XCTAssertEqual(listings, [["weather"]], "told of a slot it already lists")
        try await phoneSets("greeting", Self.document("Good morning"), revision: 1)
        await cache.fetch()
        XCTAssertEqual(listings, [["weather"], ["greeting", "weather"]], "a new slot was not told of")
        try await phoneClears("weather")
        await cache.fetch()
        XCTAssertEqual(listings.last, ["greeting"], "a cleared slot was not told of")
        XCTAssertEqual(listings.count, 3)
    }

    /// A slot the copy already holds that the picker was never told of (kept by a build that told
    /// it nothing) is told of at the next fetch that reads the feed, though it brings nothing new.
    func testASlotKeptBeforeThePickerWasToldIsToldOf() async throws {
        try await phoneSets("greeting", Self.document("Good morning"), revision: 1)
        await cache.fetch()
        defaults.removeObject(forKey: WatchSurfaceCache.listedKey)
        listings = []
        await cache.fetch()
        XCTAssertEqual(reloads, 1, "the second fetch was to bring nothing new")
        XCTAssertEqual(listings, [["greeting"]])
    }

    /// The names last told go before the copy changes and come back once the picker was told: a
    /// process that ends between the two leaves none, so the next fetch tells whatever the slots
    /// are by then, the ones told before included.
    func testNoNamesAreKeptAsToldWhileTheCopyChanges() async throws {
        try await phoneSets("weather", Self.document("rain"), revision: 1)
        await cache.fetch()
        XCTAssertEqual(defaults.stringArray(forKey: WatchSurfaceCache.listedKey), ["weather"])
        try await phoneSets("greeting", Self.document("Good morning"), revision: 1)
        // Unreadable in the feed for want of its image, so it is read by name after the rest is taken.
        try await phoneSets("lamp", Self.document("on"), revision: 1, images: ["bulb": Data([1])])
        await zone.garble(["lamp"])
        var midway: (slots: [String], told: [String]?)?
        await zone.whenFetching { [unowned self] in
            midway = (store.slots(), defaults.stringArray(forKey: WatchSurfaceCache.listedKey))
        }
        await cache.fetch()
        XCTAssertEqual(midway?.slots, ["greeting", "weather"], "the read by name was to come after the copy changed")
        XCTAssertNotNil(midway)
        XCTAssertNil(midway?.told, "a process ended here would leave the picker's old names as told")
        XCTAssertEqual(defaults.stringArray(forKey: WatchSurfaceCache.listedKey), ["greeting", "lamp", "weather"])
    }

    func testMissingDropsTheCache() async throws {
        // A deletion in the feed.
        try await phoneSets("weather", Self.document("rain"), revision: 3)
        try await phoneSets("lamp", Self.document("on"), revision: 5)
        await cache.fetch()
        try await phoneClears("weather")
        await cache.fetch()
        XCTAssertEqual(store.slots(), ["lamp"])
        XCTAssertTrue(store.imageNames(slot: "weather").isEmpty)

        // A slot the feed read from the start does not list, which a fetch by name finds gone.
        await database.expireChangeTokens()
        var old = WidgetDocument.read(Self.document("left over"), from: .store).document
        old.revision = 2
        try store.keep(old, slot: "old")
        await cache.fetch()
        XCTAssertEqual(store.slots(), ["lamp"], "a slot whose record is gone stayed cached")
    }

    /// A clear is a tombstone, which a feed read from the start reports as a removal too, so the
    /// watch confirms it without a fetch by name.
    func testATombstoneReadFromTheStartDropsTheSlot() async throws {
        try await phoneSets("weather", Self.document("rain"), revision: 3)
        await cache.fetch()
        try await phoneClears("weather")
        await database.expireChangeTokens()
        await zone.fail(feed: false, fetch: true)
        await cache.fetch()
        XCTAssertEqual(store.slots(), [], "a cleared slot stayed on the watch")
    }

    /// The group refusing a write (full, or its folder locked): the feed's token stays, so the
    /// next fetch reads the same change again and keeps it, where a token past it never would.
    func testAFailedWriteKeepsTheToken() async throws {
        try await phoneSets("weather", Self.document("rain"), revision: 3)
        await cache.fetch()
        try await phoneSets("weather", Self.document("sun"), revision: 4)
        try await locked { await cache.fetch() }
        XCTAssertEqual(store.read(slot: "weather")?.document.revision, 3)
        await cache.fetch()
        XCTAssertEqual(store.read(slot: "weather")?.document.revision, 4, "a change whose write failed was never read again")
    }

    func testAFailedRemoveKeepsTheToken() async throws {
        try await phoneSets("weather", Self.document("rain"), revision: 3)
        await cache.fetch()
        try await phoneClears("weather")
        try await locked { await cache.fetch() }
        XCTAssertEqual(store.slots(), ["weather"])
        XCTAssertTrue(cache.said.contains("weather gone from the records, not removed from this copy ("), cache.said)
        XCTAssertTrue(cache.said.hasSuffix("; the token kept back"), cache.said)
        await cache.fetch()
        XCTAssertEqual(store.slots(), [], "a deletion whose removal failed was never read again")
    }

    /// A write failing part-way through a slot with images leaves the cached document with every
    /// image it names, so a watch off the network still draws it; the next fetch finishes it.
    func testAFailedWriteLeavesTheCachedImages() async throws {
        try await phoneSets("weather", Self.document("rain"), revision: 3, images: ["sky": Data([1]), "sun": Data([2])])
        await cache.fetch()
        try await phoneSets("weather", Self.document("snow"), revision: 4, images: ["sky": Data([3]), "moon": Data([4])])
        // A folder where moon's file goes: its write fails, after sun's removal would have been done.
        let moon = store.image(slot: "weather", name: "moon")
        try FileManager.default.createDirectory(at: moon, withIntermediateDirectories: true)
        try Data().write(to: moon.appendingPathComponent("in-the-way"))
        await cache.fetch()
        XCTAssertEqual(store.read(slot: "weather")?.document.revision, 3)
        XCTAssertEqual(store.imageData(slot: "weather", name: "sun"), Data([2]), "the cached document lost an image it names")

        try FileManager.default.removeItem(at: moon)
        await cache.fetch()
        XCTAssertEqual(store.read(slot: "weather")?.document.revision, 4)
        XCTAssertEqual(store.imageData(slot: "weather", name: "moon"), Data([4]))
        XCTAssertEqual(store.imageData(slot: "weather", name: "sky"), Data([3]))
        XCTAssertEqual(store.imageNames(slot: "weather"), ["moon", "sky"])
    }

    /// A deletion is taken whether or not the cached document can be read just now.
    func testADeletionTakesAnUnreadableSlot() async throws {
        try await phoneSets("weather", Self.document("rain"), revision: 3)
        await cache.fetch()
        let path = store.url(slot: "weather").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path) }
        XCTAssertNil(store.read(slot: "weather"))
        try await phoneClears("weather")
        await cache.fetch()
        try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path)
        await cache.fetch()
        XCTAssertFalse(FileManager.default.fileExists(atPath: path), "a deleted slot stayed because it could not be read")
        XCTAssertEqual(store.slots(), [])
    }

    /// A record the feed hands unreadable once is not skipped for good: it is asked for by name
    /// at the next fetch, though the token has moved past it.
    func testARecordUnreadableOnceIsReadAgain() async throws {
        try await phoneSets("weather", Self.document("rain"), revision: 3, images: ["sky": Data([1])])
        await cache.fetch()
        try await phoneSets("weather", Self.document("snow"), revision: 4, images: ["sky": Data([2])])
        // Unreadable in the feed and not fetched by name either: the next fetch asks again.
        await zone.garble(["weather"])
        await zone.fail(feed: false, fetch: true)
        await cache.fetch()
        XCTAssertEqual(store.read(slot: "weather")?.document.revision, 3)
        await zone.fail(feed: false, fetch: false)
        await cache.fetch()
        XCTAssertEqual(store.read(slot: "weather")?.document.revision, 4, "a record read unreadable once was skipped for good")
        XCTAssertEqual(store.imageData(slot: "weather", name: "sky"), Data([2]))
    }

    /// Runs `body` with the store's folder read-only, so every write and removal in it fails.
    private func locked(_ body: () async -> Void) async throws {
        let manager = FileManager.default
        try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        await body()
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
    }

    func testQueryOmissionKeepsIt() async throws {
        try await phoneSets("weather", Self.document("rain"), revision: 3)
        await cache.fetch()
        // The feed read afresh leaves the slot out, though its record is there: asked for by
        // name, it is found, and kept.
        await database.expireChangeTokens()
        await zone.omit(["weather"])
        let read = await cache.fetch()
        XCTAssertTrue(read)
        XCTAssertEqual(store.slots(), ["weather"], "a slot the feed omitted but a fetch returns was dropped")
    }

    func testNetworkErrorKeepsIt() async throws {
        try await phoneSets("weather", Self.document("rain"), revision: 3)
        await cache.fetch()
        let before = store.read(slot: "weather")

        await zone.fail(feed: true, fetch: true)
        let read = await cache.fetch()
        XCTAssertFalse(read)
        XCTAssertEqual(store.read(slot: "weather"), before)

        // The feed read afresh, the fetch by name failing: an answer that is not "gone" keeps it,
        // though the record went before the read. The phone clears with a tombstone, which any
        // feed reports; a record gone outright (the zone reset, say) a feed from the start does not.
        await database.expireChangeTokens()
        try await database.delete([SurfaceRecord.id(slot: "weather")])
        await zone.fail(feed: false, fetch: true)
        await cache.fetch()
        XCTAssertEqual(store.read(slot: "weather"), before, "a failed fetch was taken for a missing record")
        XCTAssertTrue(cache.said.contains("weather not read by name (unavailable"), cache.said)

        // Unconfirmed, it is asked about again: the next read starts from the beginning. A read
        // from the start that lists no slot at all confirms no removal and holds its token back,
        // so the answer by name that no record is there takes the slot only at a later read from
        // the start that lists another.
        await zone.fail(feed: false, fetch: false)
        await cache.fetch()
        XCTAssertEqual(store.read(slot: "weather"), before, "a read from the start that listed nothing took the slot")
        XCTAssertTrue(cache.said.contains("the feed from the start listed no slot"), cache.said)
        try await phoneSets("lamp", Self.document("on"), revision: 1)
        await cache.fetch()
        XCTAssertEqual(store.slots(), ["lamp"], "a slot left unconfirmed was never asked about again")
        XCTAssertTrue(cache.said.contains("weather removed: not in the feed from the start and no record by name"), cache.said)
    }

    /// A record whose document this device's reader refuses is said as refused, not as held.
    func testARefusedDocumentIsSaidAsRefused() async throws {
        try await phoneSets("agenda", "not a document", revision: 1)
        await cache.fetch()
        XCTAssertEqual(store.slots(), [])
        XCTAssertTrue(cache.said.contains("agenda at 1 refused by this device's reader"), cache.said)
        XCTAssertFalse(cache.said.contains("not a document"), "a line held what the slot holds")
    }

    func testRecordIsReadNotTrusted() async throws {
        // A document the phone should never have saved: a node the reader refuses, a colour that
        // is not a case, a gauge past its bounds.
        let text = #"""
        {"version": 1, "families": {"default": {"kind": "vstack", "children": [
          {"kind": "text", "text": "kept", "colour": "chartreuse"},
          {"kind": "blink"},
          {"kind": "gauge", "value": 12, "min": 0, "max": 10}
        ]}}}
        """#
        try await phoneSets("odd", text, revision: 7)
        await cache.fetch()
        var expected = WidgetDocument.read(text, from: .store)
        XCTAssertFalse(expected.notes.isEmpty, "the fixture is read whole, so the test cannot fail")
        expected.document.revision = 7
        XCTAssertEqual(store.read(slot: "odd")?.document, expected.document, "the watch kept the record's words unjudged")
        XCTAssertFalse(store.read(slot: "odd")?.document.text.contains("blink") ?? true)
    }
}
