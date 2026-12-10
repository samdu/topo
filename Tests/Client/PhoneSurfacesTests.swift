import TopoCore
import TopoCoreTesting
import TopoTools
import XCTest

@testable import Topo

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
        let reply = await Self.set(WidgetSlotEdits(store: store, expect: { _, _ in }, changed: { _, _ in }), "one-more", "one more")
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
}
