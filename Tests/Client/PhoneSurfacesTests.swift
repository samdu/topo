import CloudKit
import TopoCore
import TopoCoreTesting
import TopoTools
import XCTest

@testable import Topo

/// The zone as a read can answer it on a phone: through to the in-memory database, or with the
/// feed or a fetch by name failing as CloudKit's do (`RecordDatabaseError.unavailable` around the
/// `CKError`, `operationCancelled` among them, or Swift's own cancellation), or answering empty: a
/// feed from the start that lists nothing, and a fetch by name whose answer lacks the id, which
/// `CloudKitRecordDatabase.fetch` reads as no record.
actor ReadingZone: ZoneDatabase, ForwardingDatabase {
    let wrapped: InMemoryRecordDatabase
    nonisolated var base: any RecordDatabase { wrapped }
    var feedThrows: (any Error)?
    var fetchThrows: (any Error)?
    var feedEmpty = false
    var fetchEmpty = false
    var omitted: Set<String> = []
    /// The tokens the feed was asked from, in order.
    private(set) var asked: [Data?] = []

    init(_ wrapped: InMemoryRecordDatabase) { self.wrapped = wrapped }

    func set(feedThrows: (any Error)? = nil, fetchThrows: (any Error)? = nil, feedEmpty: Bool = false, fetchEmpty: Bool = false,
             omitted: Set<String> = []) {
        self.feedThrows = feedThrows
        self.fetchThrows = fetchThrows
        self.feedEmpty = feedEmpty
        self.fetchEmpty = fetchEmpty
        self.omitted = omitted
    }

    func fetch(_ ids: [RecordID], through base: any RecordDatabase) async throws -> [RecordID: Record] {
        if let fetchThrows { throw fetchThrows }
        if fetchEmpty { return [:] }
        return try await base.fetch(ids)
    }
    func delete(_ ids: [RecordID]) async throws { try await wrapped.delete(ids) }
    func changes(ofType type: String, since token: Data?) async throws -> RecordChanges {
        asked.append(token)
        if let feedThrows { throw feedThrows }
        var changes = try await wrapped.changes(ofType: type, since: token)
        if feedEmpty { changes.changed = []; changes.deleted = [] }
        changes.changed.removeAll { SurfaceRecord.slot(of: $0.id).map(omitted.contains) ?? false }
        return changes
    }
}

/// The phone following every `Surface` record into its own group (`PhoneSurfaces`, the watch's
/// `SurfaceCache` with the phone as a writer): any device's slot is kept at the record's revision,
/// the phone's own write come back changes nothing, a write the phone has not yet saved is never
/// overwritten by a fetch, and a sign-out keeps nothing a fetch read before it.
@MainActor
final class PhoneSurfacesTests: XCTestCase {
    private var folder: URL!
    private var store: SurfaceStore!
    private var database: InMemoryRecordDatabase!
    private var defaults: UserDefaults!
    private var login: LoginLife!
    private var sync: SurfaceSync!
    private var signedIn = true
    private var reloads = 0

    nonisolated static let hub = "mac-hub"

    static func document(_ words: String, lamp: Bool? = nil) -> String {
        guard let lamp else { return #"{"version": 1, "families": {"default": {"kind": "text", "text": "\#(words)"}}}"# }
        return #"{"version": 1, "families": {"default": {"kind": "vstack", "children": [{"kind": "text", "text": "\#(words)"}, "#
            + #"{"kind": "toggle", "id": "lamp", "on": \#(lamp), "label": "Lamp", "action": {"kind": "turn", "say": "lamp"}}]}}}"#
    }

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("phone-surfaces-\(UUID().uuidString)")
        store = SurfaceStore(folder: folder)
        database = InMemoryRecordDatabase()
        defaults = UserDefaults(suiteName: "phone-surfaces-\(UUID().uuidString)")!
        login = LoginLife()
        signedIn = true
        reloads = 0
        sync = online()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// The phone's writes, reaching the records.
    private func online() -> SurfaceSync {
        let (store, database) = (store!, database!)
        return SurfaceSync(records: { SurfaceRecords(database: database) }, ensureZone: {}, store: { store }, runner: "phone-1",
                           defaults: defaults, login: login)
    }

    /// The phone's writes with no records to reach: what they owe stays owed.
    private func offline() -> SurfaceSync {
        let store = store!
        return SurfaceSync(records: { nil }, ensureZone: {}, store: { store }, runner: "phone-1", defaults: defaults, login: login)
    }

    private func cache(_ writer: SurfaceCache.Writer? = nil) -> SurfaceCache {
        let writer = writer ?? PhoneSurfaces.writer(me: "phone-1", sync: sync, login: login, signedIn: { [unowned self] in signedIn })
        return SurfaceCache(records: SurfaceRecords(database: database), store: store, defaults: defaults,
                            environment: .development, writer: writer, changed: { [unowned self] in reloads += 1 })
    }

    /// Another device's save of the slot, over a fresh read, at the record's next revision.
    private func saves(_ slot: String, _ words: String, lamp: Bool? = nil, runner: String = PhoneSurfacesTests.hub,
                       images: [String: Data] = [:]) async throws {
        let records = SurfaceRecords(database: database)
        let read = try await records.read(slot: slot)
        let surface = SurfaceRecord(slot: slot, document: Self.document(words, lamp: lamp), revision: read.revision + 1,
                                    updated: Date(), runner: runner, images: images)
        try await records.save(surface, over: read)
    }

    private func clears(_ slot: String, runner: String = PhoneSurfacesTests.hub) async throws {
        let records = SurfaceRecords(database: database)
        try await records.clear(slot: slot, runner: runner, at: Date(), over: records.read(slot: slot))
    }

    private func record(_ slot: String) async throws -> SurfaceRecord? {
        guard case .live(let surface, _) = try await SurfaceRecords(database: database).read(slot: slot) else { return nil }
        return surface
    }

    /// The phone's own `topo widget set`, as the tool makes it: owed, written, owed again.
    @discardableResult
    private func phoneSets(_ slot: String, _ words: String, lamp: Bool? = nil) throws -> Int {
        try sync.expect(slot: slot)
        let revision = try store.write(WidgetDocument.read(Self.document(words, lamp: lamp)).document, slot: slot)
        sync.writes.owe(.whole, slot: slot)
        return revision
    }

    /// Whether the slot's kept document says `words`, whatever its revision.
    private func says(_ slot: String, _ words: String, lamp: Bool? = nil) -> Bool {
        guard let kept = store.read(slot: slot)?.document else { return false }
        var expected = WidgetDocument.read(Self.document(words, lamp: lamp), from: .store).document
        expected.revision = kept.revision
        return kept == expected
    }

    /// Every runner's record is the person's slot and is kept, with its images, at the record's
    /// revision: the hub's, another phone's, and this phone's own from an earlier install.
    func testEveryRunnersSlotIsKeptAtTheRecordsRevision() async throws {
        try await saves("agenda", "standup at ten", images: ["sky": Data([0x89, 1])])
        try await saves("tides", "from the other phone", runner: "phone-0")
        try await saves("tides", "again")
        try await saves("weather", "mine before", runner: "phone-1")
        let read = await cache().fetch()
        XCTAssertTrue(read)
        XCTAssertEqual(store.slots(), ["agenda", "tides", "weather"])
        XCTAssertTrue(says("agenda", "standup at ten"))
        XCTAssertTrue(says("tides", "again"))
        XCTAssertTrue(says("weather", "mine before"))
        XCTAssertEqual(store.read(slot: "tides")?.document.revision, 2, "the record's revision was not the one kept")
        XCTAssertEqual(store.imageData(slot: "agenda", name: "sky"), Data([0x89, 1]))
        XCTAssertEqual(reloads, 1)

        // Nothing moved: no write, no reload.
        await cache().fetch()
        XCTAssertEqual(reloads, 1)
    }

    /// A slot the phone wrote is rewritten by another device's later record, and the phone's next
    /// write is the slot's next revision on the record.
    func testAnotherDevicesLaterWriteReplacesThePhonesAndTheNextIsTheSlotsNext() async throws {
        try phoneSets("agenda", "the phone's")
        await sync.flush()
        let first = try await record("agenda")
        XCTAssertEqual(first?.revision, 1)
        try await saves("agenda", "the hub's")
        await cache().fetch()
        XCTAssertTrue(says("agenda", "the hub's"))
        XCTAssertEqual(store.read(slot: "agenda")?.document.revision, 2)

        let next = try phoneSets("agenda", "the phone's again")
        XCTAssertEqual(next, 3)
        await sync.flush()
        let saved = try await record("agenda")
        XCTAssertEqual(saved?.revision, 3)
        XCTAssertEqual(saved?.runner, "phone-1")
    }

    /// A write the phone owes and has not yet saved is never overwritten by a fetch: the record is
    /// older than what the phone holds. The slot is asked for again by name, and once the phone's
    /// save has landed over the record (read again and made over it), the phone's write stands,
    /// and its record, come back, changes nothing.
    func testAFetchNeverClobbersAnOwedWrite() async throws {
        try await saves("agenda", "the hub's")
        await cache().fetch()
        sync = offline()
        try phoneSets("agenda", "the phone's")
        await sync.flush()
        XCTAssertEqual(sync.pending, ["agenda"])
        // The hub writes again meanwhile; the fetch leaves the phone's write and its revision.
        try await saves("agenda", "the hub's again")
        let held = store.read(slot: "agenda")?.document.revision
        reloads = 0
        await cache().fetch()
        XCTAssertTrue(says("agenda", "the phone's"), "a fetch wrote the record over the phone's owed write")
        XCTAssertEqual(store.read(slot: "agenda")?.document.revision, held)
        XCTAssertEqual(reloads, 0)
        XCTAssertEqual(defaults.stringArray(forKey: SurfaceCache.recheckKey), ["agenda"], "not asked for again")
        // Asked for by name with nothing new on the feed, it is left again, and said as owed.
        let follower = cache()
        await follower.fetch()
        XCTAssertTrue(follower.said.contains("agenda at 2 left: this device owes it a write"),
                      "a slot asked for by name and left again was not said as owed: \(follower.said)")
        // A clear on the record while the write is owed is left too.
        try await clears("agenda")
        await cache().fetch()
        XCTAssertTrue(says("agenda", "the phone's"), "a fetch took away the phone's owed write")

        // Online again: the save is read over the tombstone and lands; the next fetch keeps it.
        sync = online()
        await sync.flush()
        XCTAssertEqual(sync.pending, [])
        let saved = try await record("agenda")
        XCTAssertEqual(saved?.runner, "phone-1")
        reloads = 0
        await cache().fetch()
        XCTAssertTrue(says("agenda", "the phone's"))
        XCTAssertEqual(reloads, 0, "the phone's own write come back was written again")
        XCTAssertEqual(defaults.stringArray(forKey: SurfaceCache.recheckKey), [])
    }

    /// A record read before the phone's own save of the slot landed is older than what the phone
    /// holds, though nothing is owed by the time it is applied: the fetch leaves the slot as the
    /// phone wrote it and asks for it again, and the next read keeps the phone's write.
    func testARecordReadBeforeThePhonesOwnSaveLandedIsLeft() async throws {
        let earlier = InMemoryRecordDatabase()
        let records = SurfaceRecords(database: earlier)
        try await records.save(SurfaceRecord(slot: "agenda", document: Self.document("the hub's"), revision: 1, updated: Date(),
                                             runner: Self.hub), over: records.read(slot: "agenda"))
        var writer = PhoneSurfaces.writer(me: "phone-1", sync: sync, login: login, signedIn: { true })
        // The marks as the read sampled them, before the phone wrote and saved the slot.
        let sampled = sync.writes.allMarks
        writer.marks = { sampled }
        try phoneSets("agenda", "the phone's")
        await sync.flush()
        XCTAssertEqual(sync.pending, [])
        let stale = SurfaceCache(records: records, store: store, defaults: defaults, environment: .development, writer: writer,
                                 changed: {})
        await stale.fetch()
        XCTAssertTrue(says("agenda", "the phone's"), "a read older than the phone's own save was kept")
        XCTAssertEqual(defaults.stringArray(forKey: SurfaceCache.recheckKey), ["agenda"], "not asked for again")

        await cache().fetch()
        XCTAssertTrue(says("agenda", "the phone's"))
        XCTAssertEqual(defaults.stringArray(forKey: SurfaceCache.recheckKey), [])
    }

    /// The hub's way of following, every record read whole (`SurfaceStore.follow(all:)`): a slot a
    /// record holds is kept, one no record holds is taken away, and a slot the device owes, or
    /// wrote since the read, is left as it is either way.
    func testFollowingEveryRecordLeavesWhatTheDeviceOwes() async throws {
        try await saves("agenda", "the hub's")
        try await saves("tides", "the hub's")
        for (slot, words) in [("tides", "mine"), ("owed", "mine"), ("gone", "stale")] {
            try store.write(WidgetDocument.read(Self.document(words)).document, slot: slot)
        }
        let reads = try await SurfaceRecords(database: database).all()
        let whole = store.follow(all: reads, me: "phone-1", owes: { ["tides", "owed"].contains($0) })
        XCTAssertTrue(whole)
        XCTAssertTrue(says("agenda", "the hub's"))
        XCTAssertTrue(says("tides", "mine"), "a record was kept over a slot the device owes")
        XCTAssertTrue(says("owed", "mine"), "a slot the device owes was taken away for having no record")
        XCTAssertFalse(store.slots().contains("gone"), "a slot no record holds was left")

        // A record that cannot be read for a slot the copy lacks: the copy is not the person's
        // slots whole.
        let broken = SurfaceRecords.Read(Record(type: SurfaceRecord.type, id: SurfaceRecord.id(slot: "broken"), fields: [:]))
        XCTAssertFalse(store.follow(all: reads + [broken], me: "phone-1", owes: { _ in false }))
        XCTAssertFalse(store.slots().contains("broken"))

        // A live record whose document the copy refuses, for a slot it lacks: not whole either.
        let refusedRead = SurfaceRecords.Read(Record(type: SurfaceRecord.type, id: SurfaceRecord.id(slot: "refused"), fields: [
            "slot": .string("refused"), "document": .string("not a document"), "revision": .int(1),
            "updated": .date(Date()), "runner": .string("mac-hub"),
        ]))
        guard case .live = refusedRead else { return XCTFail("the record should read live") }
        XCTAssertFalse(store.follow(all: reads + [refusedRead], me: "phone-1", owes: { _ in false }))
        XCTAssertFalse(store.slots().contains("refused"))
    }

    /// A toggle tapped on a slot the hub wrote: the phone's state is laid on the hub's document
    /// as the record holds it, as the slot's next revision, and the hub's next `set` lands over it
    /// and is followed.
    func testAToggleOnTheHubsSlotIsSavedAndTheHubsNextSetLands() async throws {
        try await saves("lamps", "the hub's", lamp: false)
        await cache().fetch()
        let revision = try XCTUnwrap(store.read(slot: "lamps")?.document.revision)
        XCTAssertEqual(revision, 1)
        // What a tap does (`WidgetActions.run`): owed, then flipped.
        sync.toggled(slot: "lamps", control: "lamp")
        XCTAssertEqual(try store.flip(slot: "lamps", control: "lamp", revision: revision), false)
        await sync.flush()
        let tapped = try await record("lamps")
        XCTAssertEqual(tapped?.revision, 2)
        XCTAssertEqual(tapped?.runner, "phone-1")
        XCTAssertEqual(tapped.map { WidgetDocument.read($0.document, from: .store).document.controls["lamp"]?.on }, true)
        // The tap's own record come back leaves the copy, and a run in flight, at its revision.
        await cache().fetch()
        XCTAssertEqual(store.read(slot: "lamps")?.document.revision, revision)
        XCTAssertTrue(says("lamps", "the hub's", lamp: true))

        try await saves("lamps", "the hub's next", lamp: true)
        let set = try await record("lamps")
        XCTAssertEqual(set?.revision, 3)
        await cache().fetch()
        XCTAssertTrue(says("lamps", "the hub's next", lamp: true))
        XCTAssertEqual(store.read(slot: "lamps")?.document.revision, 3)
    }

    /// A tap on a copy that cannot be read just now stays owed: nothing is laid on the record, and
    /// once the copy reads again the tap's state is saved.
    func testATapOnACopyThatCannotBeReadStaysOwed() async throws {
        try await saves("lamps", "the hub's", lamp: false)
        await cache().fetch()
        sync = offline()
        sync.toggled(slot: "lamps", control: "lamp")
        XCTAssertEqual(try store.flip(slot: "lamps", control: "lamp", revision: 1), false)
        let copy = try Data(contentsOf: store.url(slot: "lamps"))
        try Data("{".utf8).write(to: store.url(slot: "lamps"))
        sync = online()
        await sync.flush()
        XCTAssertEqual(sync.pending, ["lamps"], "a tap on a copy that could not be read was settled")
        let before = try await record("lamps")
        XCTAssertEqual(before?.runner, Self.hub)

        try copy.write(to: store.url(slot: "lamps"))
        await sync.flush()
        XCTAssertEqual(sync.pending, [])
        let after = try await record("lamps")
        XCTAssertEqual(after.map { WidgetDocument.read($0.document, from: .store).document.controls["lamp"]?.on }, true)
    }

    /// An image is laid on the record as it is, through the app's own composer: the record's other
    /// images and its newer document stay.
    func testAnImageIsLaidOnTheRecordsOtherImages() async throws {
        try await saves("agenda", "the hub's", images: ["sky": Data([1]), "sea": Data([2])])
        await cache().fetch()
        try await saves("agenda", "the hub's next", images: ["sky": Data([1]), "sea": Data([2]), "moon": Data([3])])
        try sync.expect(slot: "agenda", .image("sky"))
        try store.writeImage(Data([9]), slot: "agenda", name: "sky")
        sync.changed(slot: "agenda", .image("sky"))
        await sync.flush()
        let found = try await record("agenda")
        let saved = try XCTUnwrap(found)
        XCTAssertEqual(saved.images, ["sky": Data([9]), "sea": Data([2]), "moon": Data([3])])
        var expected = WidgetDocument.read(Self.document("the hub's next"), from: .store).document
        let laid = WidgetDocument.read(saved.document, from: .store).document
        expected.revision = laid.revision
        XCTAssertEqual(laid, expected, "the record's newer document was not kept")
        XCTAssertEqual(saved.runner, "phone-1")
    }

    /// The hub's `topo widget poll`, its edits wired to the writes as `HubWidgetTool.make` wires
    /// them: the poll alone is laid on the record's document as the phone's newer write left it,
    /// and the phone's follower keeps it, so the phone's extension fetches what the hub's mind set.
    func testTheHubsPollIsLaidOnTheRecordAndThePhoneFollowsIt() async throws {
        try await saves("news", "the hub's")
        let hub = SurfaceStore(folder: folder.appendingPathComponent("hub", isDirectory: true))
        let records = SurfaceRecords(database: database)
        let writes = SurfaceWrites(records: { records }, runner: Self.hub, ensureZone: {},
                                   compose: { slot, owed, read in hub.target(slot: slot, owed: owed, over: read) },
                                   owed: [:], keep: { _ in }, saved: { slot, revision in try? hub.noteRevision(revision, slot: slot) })
        let reads = try await records.all()
        XCTAssertTrue(hub.follow(all: reads, me: Self.hub, owes: { _ in false }))
        await cache().fetch()
        try phoneSets("news", "the phone's")
        await sync.flush()

        let edits = WidgetSlotEdits(store: hub,
                                    expect: { slots, owed in try await MainActor.run { for slot in slots { try writes.expect(owed, slot: slot) } } },
                                    changed: { slots, owed in await MainActor.run { for slot in slots { writes.owe(owed, slot: slot) } } },
                                    layout: .skipped)
        let reply = await edits.poll("news", .init(url: "https://example.com/n", every: "30"))
        XCTAssertEqual(reply.text, "poll: news, https://example.com/n every 30 min\n")
        await writes.flush()
        let found = try await record("news")
        let saved = try XCTUnwrap(found)
        XCTAssertEqual(saved.runner, Self.hub)
        var expected = WidgetDocument.read(Self.document("the phone's"), from: .store).document
        expected.poll = WidgetPoll(url: "https://example.com/n", every: 30)
        let laid = WidgetDocument.read(saved.document, from: .store).document
        expected.revision = laid.revision
        XCTAssertEqual(laid, expected, "the poll was not laid on the phone's newer document")

        await cache().fetch()
        XCTAssertEqual(store.read(slot: "news")?.document.poll, WidgetPoll(url: "https://example.com/n", every: 30))
        XCTAssertEqual(WidgetSlotEdits.lines(slot: "news", store: hub, behind: nil).last,
                       "  poll result unavailable: phone not reachable; topo --device iphone widget lists it")
    }

    /// A toggle tapped on an older copy while another device's newer design is on the record: the
    /// state goes on the newer design, which the fetch then brings.
    func testATapOnAnOlderCopyKeepsTheRecordsNewerDesign() async throws {
        try await saves("lamps", "old", lamp: false)
        await cache().fetch()
        try await saves("lamps", "new", lamp: false)
        sync.toggled(slot: "lamps", control: "lamp")
        _ = try store.flip(slot: "lamps", control: "lamp", revision: 1)
        await sync.flush()
        await cache().fetch()
        XCTAssertTrue(says("lamps", "new", lamp: true))
        XCTAssertEqual(store.read(slot: "lamps")?.document.revision, 3)
    }

    /// A slot cleared on another device leaves the group, whoever wrote it; a whole read of the
    /// feed takes away a slot no record holds, and leaves one the phone owes.
    func testAClearAndAWholeReadTakeAnySlotTheRecordsDoNotHold() async throws {
        try phoneSets("mine", "the phone's")
        await sync.flush()
        try await saves("agenda", "the hub's")
        await cache().fetch()
        try await clears("mine")
        await cache().fetch()
        XCTAssertEqual(store.slots(), ["agenda"], "a clear on another device left the phone's slot")

        try store.write(WidgetDocument.read(Self.document("stray")).document, slot: "stray")
        sync = offline()
        try phoneSets("owed", "not yet saved")
        SurfaceCache.forget(defaults)
        await cache().fetch()
        XCTAssertEqual(store.slots(), ["agenda", "owed"])
    }

    /// The slot limit is the person's: slots the hub wrote, followed here, count with the phone's.
    func testTheSlotLimitCountsTheHubsSlots() async throws {
        for index in 0..<WidgetDocument.slotLimit { try await saves("hub-\(index)", "slot \(index)") }
        await cache().fetch()
        let reply = await Self.set(WidgetSlotEdits(store: store, expect: { _, _ in }, changed: { _, _ in }, layout: .skipped), "one-more", "one more")
        XCTAssertEqual(reply.status, ToolReply.refused, reply.text)
        XCTAssertNil(store.read(slot: "one-more"))
    }

    /// `topo widget set` of `slot`, as the tool makes it, off the main actor.
    private nonisolated static func set(_ edits: WidgetSlotEdits, _ slot: String, _ words: String) async -> ToolReply {
        await edits.set(slot, document(words)) { _ in .ok }
    }

    /// A sign-out while a fetch is out: the group was emptied and the token forgotten, and nothing
    /// the fetch read is written after it; the next login reads from the start.
    func testASignOutDuringAFetchKeepsNothing() async throws {
        PhoneSurfaces.install(login: login, defaults: defaults)
        try await saves("agenda", "the hub's")
        await cache().fetch()
        try await saves("lamp", "on")
        var writer = PhoneSurfaces.writer(me: "phone-1", sync: sync, login: login, signedIn: { [unowned self] in signedIn })
        writer.owes = { [unowned self] _ in
            login.end()
            signedIn = false
            try? store.removeEverything()
            return false
        }
        let follower = cache(writer)
        let read = await follower.fetch()
        XCTAssertFalse(read)
        XCTAssertEqual(follower.said, SurfaceCache.signedOut)
        XCTAssertEqual(store.slots(), [], "a fetch wrote a slot after the sign-out")
        XCTAssertNil(defaults.object(forKey: SurfaceCache.feedKey), "the token outlived the sign-out")

        // Signed out, nothing is fetched at all.
        await cache().fetch()
        XCTAssertEqual(store.slots(), [])
    }

    // MARK: A read that fails, is cancelled or sees nothing (#958)

    /// CloudKit's cancellation as the follower sees it, through `CloudKitRecordDatabase.mapped`.
    nonisolated static let cancelled = RecordDatabaseError.unavailable(underlying: CKError(.operationCancelled))

    private func cache(over zone: ReadingZone) -> SurfaceCache {
        let writer = PhoneSurfaces.writer(me: "phone-1", sync: sync, login: login, signedIn: { [unowned self] in signedIn })
        return SurfaceCache(records: SurfaceRecords(database: zone), store: store, defaults: defaults,
                            environment: .development, writer: writer, changed: { [unowned self] in reloads += 1 })
    }

    /// The four slots the hub wrote, followed into the phone's copy.
    private func followsFourSlots(over zone: ReadingZone) async throws {
        for slot in ["bus", "buttons", "claude-usage", "weather"] { try await saves(slot, "the hub's \(slot)") }
        await cache(over: zone).fetch()
        XCTAssertEqual(store.slots(), ["bus", "buttons", "claude-usage", "weather"])
    }

    /// A read from the start (a relaunch with no token kept) whose feed lists no slot and whose
    /// fetches by name answer nothing confirms no removal: every slot stays, the line says why,
    /// and a later write of the hub's still lands.
    func testAReadFromTheStartThatSeesNothingRemovesNothing() async throws {
        let zone = ReadingZone(database)
        try await followsFourSlots(over: zone)
        defaults.removeObject(forKey: SurfaceCache.feedKey)
        await zone.set(feedEmpty: true, fetchEmpty: true)
        let follower = cache(over: zone)
        let read = await follower.fetch()
        XCTAssertTrue(read)
        XCTAssertEqual(store.slots(), ["bus", "buttons", "claude-usage", "weather"], "an empty read took the slots: \(follower.said)")
        XCTAssertTrue(follower.said.contains("the feed from the start listed no slot; the 4 slots this copy held asked for by name"), follower.said)
        XCTAssertFalse(follower.said.contains("removed"), follower.said)
        XCTAssertNil(defaults.object(forKey: SurfaceCache.feedKey), "an empty read's token was kept")

        // The next fetch reads from the start again, and takes what it lists.
        await zone.set()
        try await saves("bus", "the hub's again")
        await cache(over: zone).fetch()
        XCTAssertTrue(says("bus", "the hub's again"))
        XCTAssertEqual(store.slots(), ["bus", "buttons", "claude-usage", "weather"])
    }

    /// A slot left behind by an empty read leaves once a tombstone for it comes, said with its cause.
    func testASlotKeptThroughAnEmptyReadGoesAtItsTombstone() async throws {
        let zone = ReadingZone(database)
        try await followsFourSlots(over: zone)
        defaults.removeObject(forKey: SurfaceCache.feedKey)
        await zone.set(feedEmpty: true, fetchEmpty: true)
        await cache(over: zone).fetch()
        await zone.set()
        try await clears("weather")
        let follower = cache(over: zone)
        await follower.fetch()
        XCTAssertEqual(store.slots(), ["bus", "buttons", "claude-usage"])
        XCTAssertTrue(follower.said.contains("weather removed: cleared or deleted in the feed"), follower.said)
    }

    /// A read from the start whose feed lists nothing still asks each cached slot by name: a record
    /// there is taken and a tombstone removes the slot, and the token is held back.
    func testAnEmptyFeedStillTakesWhatEachSlotsReadByNameFinds() async throws {
        let zone = ReadingZone(database)
        try await followsFourSlots(over: zone)
        try await clears("weather")
        try await saves("bus", "the hub's again")
        await database.expireChangeTokens()
        await zone.set(feedEmpty: true)
        let follower = cache(over: zone)
        await follower.fetch()
        XCTAssertEqual(store.slots(), ["bus", "buttons", "claude-usage"])
        XCTAssertTrue(says("bus", "the hub's again"))
        XCTAssertTrue(follower.said.contains("weather removed: a tombstone by name"), follower.said)
        XCTAssertTrue(follower.said.contains("the token kept back"), follower.said)
        await zone.set()
        await cache(over: zone).fetch()
        let next = await zone.asked
        XCTAssertEqual(next.last, .some(nil), "the fetch after an empty read did not read from the start")
    }

    /// A read from the start that lists other slots still takes one whose record is gone by name,
    /// and says how the removal was confirmed.
    func testARemovalSaysHowItWasConfirmed() async throws {
        let zone = ReadingZone(database)
        try await followsFourSlots(over: zone)
        try await database.delete([SurfaceRecord.id(slot: "bus")])
        await database.expireChangeTokens()
        let follower = cache(over: zone)
        await follower.fetch()
        XCTAssertEqual(store.slots(), ["buttons", "claude-usage", "weather"])
        XCTAssertTrue(follower.said.contains("bus removed: not in the feed from the start and no record by name"), follower.said)
    }

    /// A read cancelled or failed, at the feed or by name, keeps every slot and the token where it
    /// was: CloudKit's `operationCancelled` and Swift's cancellation alike.
    func testACancelledOrFailedReadRemovesNothing() async throws {
        for failure in [Self.cancelled, CancellationError(), RecordDatabaseError.unavailable(underlying: URLError(.notConnectedToInternet))] as [any Error] {
            try await setUp()
            let zone = ReadingZone(database)
            try await followsFourSlots(over: zone)
            let token = defaults.dictionary(forKey: SurfaceCache.feedKey)?["token"] as? Data
            XCTAssertNotNil(token)

            // The feed.
            await zone.set(feedThrows: failure)
            let read = await cache(over: zone).fetch()
            XCTAssertFalse(read)
            XCTAssertEqual(store.slots(), ["bus", "buttons", "claude-usage", "weather"], "\(failure)")
            XCTAssertEqual(defaults.dictionary(forKey: SurfaceCache.feedKey)?["token"] as? Data, token, "\(failure)")

            // The fetch by name, under a read from the start that leaves a slot out.
            await database.expireChangeTokens()
            await zone.set(fetchThrows: failure, omitted: ["weather"])
            let follower = cache(over: zone)
            await follower.fetch()
            XCTAssertEqual(store.slots(), ["bus", "buttons", "claude-usage", "weather"], "\(failure): \(follower.said)")
            XCTAssertTrue(follower.said.contains("the token kept back"), follower.said)
            try? FileManager.default.removeItem(at: folder)
        }
    }

    /// The copy emptied at a login's end, which forgets the token, and the sign-in's fetch failing
    /// (iCloud away): the next fetch, which coming to the front makes, reads from the start and
    /// fills the copy again with no record having changed.
    func testACopyEmptiedAtALoginsEndRefillsAtTheNextFetch() async throws {
        let zone = ReadingZone(database)
        PhoneSurfaces.install(login: login, defaults: defaults)
        try await followsFourSlots(over: zone)
        SurfaceReloader(reloadKind: { _ in }, reloadEverything: {}, reloadControlKind: { _ in }, reloadEveryControl: {},
                        schedule: { _, _ in }).forget(store, because: .loginGone)
        login.end()
        XCTAssertEqual(store.slots(), [])
        login = LoginLife()

        await zone.set(feedThrows: Self.cancelled)
        await cache(over: zone).fetch()
        XCTAssertEqual(store.slots(), [])
        await zone.set()
        await cache(over: zone).fetch()
        XCTAssertEqual(store.slots(), ["bus", "buttons", "claude-usage", "weather"])
        let asked = await zone.asked
        XCTAssertEqual(asked.suffix(2), [nil, nil], "a fetch after the login's end was offered the old token")
    }

    /// The copy emptied at a login's end and the next read from the start answering empty: it keeps
    /// no token, so the fetch after it reads from the start and fills the copy again.
    func testAnEmptyReadOverAnEmptiedCopyKeepsNoToken() async throws {
        let zone = ReadingZone(database)
        PhoneSurfaces.install(login: login, defaults: defaults)
        try await followsFourSlots(over: zone)
        SurfaceReloader(reloadKind: { _ in }, reloadEverything: {}, reloadControlKind: { _ in }, reloadEveryControl: {},
                        schedule: { _, _ in }).forget(store, because: .loginGone)
        login.end()
        login = LoginLife()

        await zone.set(feedEmpty: true)
        let follower = cache(over: zone)
        await follower.fetch()
        XCTAssertEqual(store.slots(), [])
        XCTAssertNil(defaults.object(forKey: SurfaceCache.feedKey), "an empty read's token was kept: \(follower.said)")
        await zone.set()
        await cache(over: zone).fetch()
        XCTAssertEqual(store.slots(), ["bus", "buttons", "claude-usage", "weather"])
    }

    /// The widget's picker: the app's default first, then the slots in the group, so it always has
    /// something to list.
    func testThePickerOffersTheDefaultWhenThereAreNoSlots() throws {
        XCTAssertEqual(SlotOptions.entries(store).map { "\($0.slot)=\($0.title)" }, ["_default=Topo"])
        XCTAssertEqual(SlotOptions.entries(nil).map(\.slot), [SurfaceStore.defaultSlot])
        try store.write(WidgetDocument.read(Self.document("on")).document, slot: "lamp")
        try store.write(WidgetDocument.read(Self.document("rain")).document, slot: "agenda")
        XCTAssertEqual(SlotOptions.entries(store).map { "\($0.slot)=\($0.title)" }, ["_default=Topo", "agenda=agenda", "lamp=lamp"])
        // The default the picker offers is drawn as an unpicked widget's is: the app's default.
        _ = try store.writeDefault(DefaultSurface.document(nil))
        for picked in [SurfaceStore.defaultSlot, nil] as [String?] {
            guard case .drawn(_, let context, _, _) = SurfaceProvider.surface(slot: picked, family: .systemSmall, at: Date(), store: store) else {
                return XCTFail("\(picked ?? "unpicked") drew nothing")
            }
            XCTAssertEqual(context.slot, SurfaceStore.defaultSlot)
        }
    }
}
