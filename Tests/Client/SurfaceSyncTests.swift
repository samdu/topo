import TopoCore
import TopoCoreTesting
import XCTest

@testable import Topo

/// The in-memory store, refusing saves or clears while told to, as iCloud does with no network. A
/// clear is a save of a tombstone, so `deletes` refuses those.
private actor Outage: ZoneDatabase, ForwardingDatabase {
    let inner = InMemoryRecordDatabase()
    nonisolated var base: any RecordDatabase { inner }
    var saves = false
    var deletes = false
    /// Whether the zone is there, as it is not on an account nothing has written to yet.
    var zone = true
    private(set) var zonesMade = 0

    func removeZone() { zone = false }
    func makeZone() { zone = true; zonesMade += 1 }

    func fail(saves: Bool, deletes: Bool) {
        self.saves = saves
        self.deletes = deletes
    }

    private func check(_ failing: Bool) throws {
        if !zone { throw RecordDatabaseError.unavailable(underlying: URLError(.resourceUnavailable)) }
        if failing { throw RecordDatabaseError.unavailable(underlying: URLError(.notConnectedToInternet)) }
    }

    func save(_ records: [Record], through base: any RecordDatabase) async throws -> [Record] {
        try check(records.contains { $0.fields["cleared"] != nil } ? deletes : saves)
        return try await base.save(records)
    }
    func delete(_ ids: [RecordID]) async throws { try check(deletes); try await inner.delete(ids) }
    func changes(ofType type: String, since token: Data?) async throws -> RecordChanges {
        try await inner.changes(ofType: type, since: token)
    }
}


/// The phone's writes to the slots' records (`SurfaceSync` over TopoCore's `SurfaceWrites`): each
/// slot's record follows its file, what did not reach iCloud is sent again, a toggle's tap is laid
/// on the record as it is, any device's record is written over after a fresh read, and a sign-out
/// sends nothing more and clears no record: the slots are the person's.
@MainActor
final class SurfaceSyncTests: XCTestCase {
    private var folder: URL!
    private var store: SurfaceStore!
    private var database: Outage!
    private var reloader: SurfaceReloader!
    private var login: LoginLife!
    private var sync: SurfaceSync!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("surface-sync-\(UUID().uuidString)")
        store = SurfaceStore(folder: folder)
        database = Outage()
        reloader = SurfaceReloader(reloadKind: { _ in }, reloadEverything: {}, schedule: { _, _ in })
        login = LoginLife()
        sync = makeSync(defaults: UserDefaults(suiteName: "surface-sync-\(UUID().uuidString)")!)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func makeSync(defaults: UserDefaults, runner: String = "phone-1", store: SurfaceStore? = nil) -> SurfaceSync {
        let database = database!, store = store ?? self.store!
        return SurfaceSync(records: { SurfaceRecords(database: database) }, ensureZone: { await database.makeZone() },
                           store: { store }, runner: runner, defaults: defaults, login: login,
                           now: { Date(timeIntervalSince1970: 100) })
    }

    private func write(_ slot: String, _ text: String = "Hi") throws -> Int {
        try store.write(WidgetDocument.read(#"{"families": {"default": {"kind": "text", "text": "\#(text)"}}}"#).document, slot: slot)
    }

    /// The slot's record while it holds the slot; a tombstone is no record.
    private func stored(_ slot: String) async -> Record? {
        let record = await database.inner.current(SurfaceRecord.id(slot: slot))
        return SurfaceRecords.Read(record).holds ? record : nil
    }

    /// Another phone's save, as its `SurfaceSync` makes it: over what it read.
    private func save(_ surface: SurfaceRecord) async throws {
        let records = SurfaceRecords(database: database)
        try await records.save(surface, over: records.read(slot: surface.slot))
    }


    func testAWriteSavesTheSlotsRecord() async throws {
        let revision = try write("weather")
        try store.writeImage(Data([0x89, 1]), slot: "weather", name: "sky")
        sync.changed(slot: "weather")
        await sync.flush()
        let found = await stored("weather")
        let record = try XCTUnwrap(found)
        let surface = try XCTUnwrap(SurfaceRecord(record))
        XCTAssertEqual(surface.revision, revision)
        XCTAssertEqual(surface.runner, "phone-1")
        XCTAssertEqual(surface.images, ["sky": Data([0x89, 1])])
        XCTAssertEqual(surface.document, store.read(slot: "weather")?.document.text)
        XCTAssertEqual(sync.pending, [])
    }

    /// No network at the write: the file is written, the slot waits, and the next write sends it.
    func testAFailedSaveIsRetriedAtTheNextWrite() async throws {
        await database.fail(saves: true, deletes: false)
        _ = try write("weather")
        sync.changed(slot: "weather")
        await sync.flush()
        let missing = await stored("weather")
        XCTAssertNil(missing)
        XCTAssertEqual(sync.pending, ["weather"], "a save that failed was forgotten")
        await database.fail(saves: false, deletes: false)
        _ = try write("tides")
        sync.changed(slot: "tides")
        await sync.flush()
        let weather = await stored("weather"), tides = await stored("tides")
        XCTAssertNotNil(weather, "the waiting slot was not sent with the next write")
        XCTAssertNotNil(tides)
        XCTAssertEqual(sync.pending, [])
    }

    /// What is owed outlives the process: a new launch's sync, reading the same defaults, sends it.
    func testAFailedSaveIsRetriedAtTheNextLaunch() async throws {
        let defaults = UserDefaults(suiteName: "surface-sync-\(UUID().uuidString)")!
        let first = makeSync(defaults: defaults)
        await database.fail(saves: true, deletes: false)
        _ = try write("weather")
        first.changed(slot: "weather")
        await first.flush()
        await database.fail(saves: false, deletes: false)
        let relaunched = makeSync(defaults: defaults)
        XCTAssertEqual(relaunched.pending, ["weather"])
        await relaunched.flush()
        let saved = await stored("weather")
        XCTAssertNotNil(saved)
    }

    func testAClearTombstonesTheRecord() async throws {
        _ = try write("weather")
        sync.changed(slot: "weather")
        await sync.flush()
        try store.remove(slot: "weather")
        sync.cleared(slot: "weather")
        await sync.flush()
        let gone = await stored("weather")
        XCTAssertNil(gone)
    }

    /// A document that cannot be read just now is not a slot cleared: its record stays, and the
    /// slot waits for the next try. Only a clear deletes.
    func testAnUnreadableDocumentIsNotACleared() async throws {
        _ = try write("weather")
        sync.changed(slot: "weather")
        await sync.flush()
        let before = await stored("weather")
        try Data("{ half a document".utf8).write(to: store.url(slot: "weather"))
        sync.changed(slot: "weather")
        await sync.flush()
        let after = await stored("weather")
        XCTAssertNotNil(after, "a document that could not be read deleted the slot's record")
        XCTAssertEqual(after, before)
        XCTAssertEqual(sync.pending, ["weather"], "the slot was taken off the waiting list with nothing sent")

        _ = try write("weather")
        await sync.flush()
        XCTAssertEqual(sync.pending, [])
    }

    /// A save is of the whole slot: an image that cannot be read just now leaves the record as it
    /// was and the save owed, never a record without the image.
    func testAnUnreadableImageKeepsTheSaveOwed() async throws {
        _ = try write("weather")
        try store.writeImage(Data([0x89, 1]), slot: "weather", name: "sky")
        sync.changed(slot: "weather")
        await sync.flush()
        let before = await stored("weather")

        let revision = try write("weather", "rain")
        let sky = store.image(slot: "weather", name: "sky").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: sky)
        sync.changed(slot: "weather")
        await sync.flush()
        let after = await stored("weather")
        XCTAssertEqual(after, before, "a record was saved without the image the slot holds")
        XCTAssertEqual(sync.pending, ["weather"])

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: sky)
        await sync.flush()
        let saved = await stored("weather")
        let surface = try XCTUnwrap(saved.flatMap(SurfaceRecord.init))
        XCTAssertEqual(surface.revision, revision)
        XCTAssertEqual(surface.images, ["sky": Data([0x89, 1])])
        XCTAssertEqual(sync.pending, [])
    }

    /// The record mirrors the file: a save owed for a slot whose document has gone deletes it.
    func testASaveForAGoneDocumentClearsTheRecord() async throws {
        _ = try write("weather")
        sync.changed(slot: "weather")
        await sync.flush()
        try store.remove(slot: "weather")
        sync.changed(slot: "weather")
        await sync.flush()
        let gone = await stored("weather")
        XCTAssertNil(gone, "a record outlived its slot's file")
        XCTAssertEqual(sync.pending, [])
    }

    /// A fresh account has no zone until something writes one; a widget can be the first.
    func testTheZoneIsMadeBeforeTheFirstSave() async throws {
        await database.removeZone()
        _ = try write("weather")
        sync.changed(slot: "weather")
        await sync.flush()
        let saved = await stored("weather")
        XCTAssertNotNil(saved, "a save on an account with no zone never made one")
        XCTAssertEqual(sync.pending, [])
    }

    /// A second write to a slot whose save is in flight, owed while the save's answer is already
    /// queued ahead of the flush it asks for: the pass must not settle the slot on the first
    /// write's save.
    func testASecondWriteDuringASaveIsNotSettledAway() async throws {
        let gate = Gate()
        await database.inner.setBeforeSave { _ in await gate.wait() }
        _ = try write("weather", "one")
        sync.changed(slot: "weather")
        for _ in 0..<10_000 where !gate.isWaiting { try await Task.sleep(for: .milliseconds(1)) }
        XCTAssertTrue(gate.isWaiting)
        let second = try write("weather", "two")
        gate.open()
        usleep(300_000) // the main actor busy while the save lands, so its answer queues first
        sync.changed(slot: "weather")
        await database.inner.setBeforeSave { _ in }
        try await Task.sleep(for: .milliseconds(300))
        await sync.flush()
        let saved = await stored("weather")
        XCTAssertEqual(saved.flatMap(SurfaceRecord.init)?.revision, second, "the second write was settled on the first's save")
        XCTAssertEqual(sync.pending, [])
    }

    /// A phone a takeover demoted writes nothing more, though its login has not ended: its role
    /// record, read after the slot's, says viewer. The new primary's record stands, and what the
    /// phone owes waits for its login's end.
    func testADemotedPhoneWritesNothingOverTheNewPrimarys() async throws {
        let defaults = UserDefaults(suiteName: "surface-sync-\(UUID().uuidString)")!
        let sync = makeSync(defaults: defaults)
        let records = SurfaceRecords(database: database.inner)
        try await records.save(SurfaceRecord(slot: "weather", document: "{}", revision: 4, updated: Date(), runner: "phone-2"),
                               over: records.read(slot: "weather"))
        _ = try await database.inner.save([DeviceRole(device: DeviceID("phone-1"), role: .viewer, setBy: DeviceID("phone-2"),
                                                      at: Date()).record(over: database.inner)])
        try sync.expect(slot: "weather")
        _ = try write("weather")
        sync.writes.owe(.whole, slot: "weather")
        await sync.flush()
        let stood = await stored("weather")
        XCTAssertEqual(stood?.string("runner"), "phone-2", "a demoted phone wrote over the new primary's slot")
        XCTAssertEqual(sync.pending, ["weather"])
        login.end()
        XCTAssertEqual(sync.pending, [], "its login's end drops what it owed")
    }

    /// A save owed before the write, and a process ended before `changed`: the relaunch still
    /// sends what the file holds.
    func testASaveOwedBeforeTheWriteOutlivesTheProcess() async throws {
        let defaults = UserDefaults(suiteName: "surface-sync-\(UUID().uuidString)")!
        try makeSync(defaults: defaults).expect(slot: "weather")
        let revision = try write("weather")
        let relaunched = makeSync(defaults: defaults)
        XCTAssertEqual(relaunched.owed, ["weather": .whole])
        await relaunched.flush()
        let saved = await stored("weather")
        XCTAssertEqual(saved.flatMap(SurfaceRecord.init)?.revision, revision)
    }

    /// No device owns a slot: a record another device left, at any revision, is written over,
    /// and the save is the slot's next revision.
    func testAnotherDevicesRecordIsWrittenOverAtTheNextRevision() async throws {
        let old = SurfaceRecord(slot: "weather", document: "{}", revision: 5, updated: Date(), runner: "mac-hub")
        try await save(old)
        _ = try write("weather", "new")
        sync.changed(slot: "weather")
        await sync.flush()
        let surface = await stored("weather").flatMap(SurfaceRecord.init)
        XCTAssertEqual(surface?.revision, 6)
        XCTAssertEqual(surface?.runner, "phone-1")
        XCTAssertEqual(sync.pending, [])
    }

    /// A toggle's tap owes that toggle alone, laid on the record's document as it is: the hub's
    /// design written since the phone's copy stays, with the phone's new state.
    func testAToggleIsLaidOnTheRecordAsItIs() async throws {
        let toggle = #"{"kind": "toggle", "id": "lamp", "on": false, "label": "Lamp", "action": {"kind": "turn", "say": "lamp"}}"#
        let mine = try store.write(WidgetDocument.read(#"{"families": {"default": \#(toggle)}}"#).document, slot: "lamps")
        sync.changed(slot: "lamps")
        await sync.flush()
        let hubs = #"{"families": {"default": {"kind": "vstack", "children": [{"kind": "text", "text": "the hub's"}, \#(toggle)]}}}"#
        try await save(SurfaceRecord(slot: "lamps", document: WidgetDocument.read(hubs).document.text, revision: mine + 1,
                                     updated: Date(), runner: "mac-hub"))
        sync.toggled(slot: "lamps", control: "lamp")
        XCTAssertEqual(try store.flip(slot: "lamps", control: "lamp", revision: mine), false)
        XCTAssertEqual(sync.owed, ["lamps": .toggle("lamp")])
        await sync.flush()
        let found = await stored("lamps")
        let surface = try XCTUnwrap(found.flatMap(SurfaceRecord.init))
        let saved = WidgetDocument.read(surface.document, from: .store).document
        XCTAssertEqual(saved.controls["lamp"]?.on, true)
        var expected = WidgetDocument.read(hubs, from: .store).document
        expected.families = expected.families.mapValues { $0.settingOn(true, ofControl: "lamp") }
        expected.revision = saved.revision
        XCTAssertEqual(saved, expected, "the hub's design was not kept under the toggle")
        XCTAssertEqual(surface.revision, mine + 2)
        XCTAssertEqual(surface.runner, "phone-1")
        XCTAssertEqual(sync.pending, [])
    }

    /// Two writers racing: the hub saves the slot between the phone's read and its save. The
    /// phone's save is refused for its tag, read again and made over the hub's record, so the
    /// later write stands and nothing was written over unread.
    func testTwoWritersRacingTheRefusedOneIsMadeAgainOverTheOther() async throws {
        _ = try write("weather", "one")
        sync.changed(slot: "weather")
        await sync.flush()
        await interleave(when: { !Self.tombstone($0) }) { records in
            let hub = SurfaceRecord(slot: "weather", document: "{}", revision: 2, updated: Date(), runner: "mac-hub")
            _ = try? await records.save(hub, over: records.read(slot: "weather"))
        }
        _ = try write("weather", "two")
        sync.changed(slot: "weather")
        await sync.flush()
        let found = await stored("weather")
        let surface = try XCTUnwrap(found.flatMap(SurfaceRecord.init))
        XCTAssertEqual(surface.runner, "phone-1")
        XCTAssertEqual(surface.revision, 3, "not made over the hub's revision")
        XCTAssertEqual(surface.document, store.read(slot: "weather")?.document.text)
        XCTAssertEqual(sync.pending, [])
    }

    /// A takeover: this phone, the old primary, has read the slot for an owed save; the new
    /// primary saves it and this phone's login ends in the gap. The save is refused for its tag
    /// and nothing more is sent: the new primary's record stands, with no owner to say so.
    func testAStaleExPrimarysWriteLosesToTheTagCheck() async throws {
        _ = try write("weather", "one")
        sync.changed(slot: "weather")
        await sync.flush()
        let box = SyncBox()
        box.sync = sync
        await interleave(when: { !Self.tombstone($0) }) { records in
            let primary = SurfaceRecord(slot: "weather", document: "{B}", revision: 2, updated: Date(), runner: "phone-B")
            _ = try? await records.save(primary, over: records.read(slot: "weather"))
            await MainActor.run { box.sync?.forget() }
        }
        _ = try write("weather", "two")
        sync.changed(slot: "weather")
        await sync.flush()
        let found = await stored("weather")
        let surface = try XCTUnwrap(found.flatMap(SurfaceRecord.init))
        XCTAssertEqual(surface.runner, "phone-B", "the old primary's write landed after its login ended")
        XCTAssertEqual(surface.document, "{B}")
        XCTAssertEqual(sync.pending, [])
    }

    /// A sign-out clears no record: the slots are the person's, and the next login's follower
    /// brings them back.
    func testASignOutLeavesTheRecords() async throws {
        _ = try write("weather")
        sync.changed(slot: "weather")
        await sync.flush()
        login.end()
        reloader.forget(store, because: .signOut)
        await sync.flush()
        let kept = await stored("weather")
        XCTAssertNotNil(kept, "a sign-out cleared the person's slot")
        XCTAssertEqual(sync.pending, [])
    }

    /// What an earlier build owed (a slot's `save` or `delete` in the defaults) is read and sent,
    /// and a sign-out's clears it owed are dropped: no record is this phone's to clear.
    func testWhatAnEarlierBuildOwedIsSent() async throws {
        let defaults = UserDefaults(suiteName: "surface-sync-\(UUID().uuidString)")!
        _ = try write("weather")
        try await save(SurfaceRecord(slot: "tides", document: "{}", revision: 1, updated: Date(), runner: "phone-1"))
        defaults.set(["weather": "save", "tides": "delete"], forKey: SurfaceSync.pendingKey)
        defaults.set(true, forKey: SurfaceSync.forgetKey)
        let relaunched = makeSync(defaults: defaults)
        XCTAssertEqual(relaunched.owed, ["weather": .whole, "tides": .clear])
        XCTAssertNil(defaults.object(forKey: SurfaceSync.pendingKey))
        XCTAssertNil(defaults.object(forKey: SurfaceSync.forgetKey))
        await relaunched.flush()
        let weather = await stored("weather"), tides = await stored("tides")
        XCTAssertNotNil(weather)
        XCTAssertNil(tides)
        XCTAssertEqual(relaunched.pending, [])
    }

    /// A write landing after the running pass's last look for more, before the loop lets go, gets
    /// a pass of its own rather than waiting on the one that has ended.
    func testAWriteAtTheEndOfAPassIsNotLeftWaiting() async throws {
        _ = try write("weather")
        _ = try write("tides")
        var landed = false
        sync.afterPass = { [unowned self] in
            guard !landed else { return }
            landed = true
            sync.changed(slot: "tides")
        }
        sync.changed(slot: "weather")
        await sync.flush()
        var tides = await stored("tides")
        for _ in 0..<200 where tides == nil {
            await Task.yield()
            tides = await stored("tides")
        }
        XCTAssertNotNil(tides, "a write at the end of a pass was left waiting for an unrelated trigger")
        XCTAssertEqual(sync.pending, [])
    }

    /// A sign-out drops what the ended login still owed: none of its slots is saved afterwards.
    func testASignOutSavesNothingTheLoginOwed() async throws {
        await database.fail(saves: true, deletes: false)
        _ = try write("weather")
        sync.changed(slot: "weather")
        await sync.flush()
        login.end()
        reloader.forget(store, because: .signOut)
        await database.fail(saves: false, deletes: false)
        await sync.flush()
        XCTAssertEqual(sync.pending, [])
        let none = await stored("weather")
        XCTAssertNil(none)
    }

    /// The first save of this phone's (runner phone-1) that `matches` runs `meanwhile` before its
    /// tag is checked: another phone's write, or a takeover, landing between the read the pass
    /// made and its compare-and-set.
    private func interleave(of runner: String = "phone-1", when matches: @escaping @Sendable (Record) -> Bool,
                            _ meanwhile: @escaping @Sendable (SurfaceRecords) async -> Void) async {
        let once = Once()
        let records = SurfaceRecords(database: database.inner)
        await database.inner.setBeforeSave { saving in
            guard saving.contains(where: { $0.fields["runner"] == .string(runner) && matches($0) }), once.first() else { return }
            await meanwhile(records)
        }
    }

    private nonisolated static func tombstone(_ record: Record) -> Bool { record.fields["cleared"] != nil }
}

/// Holds a save until opened; `open` is synchronous, so a test can open it and keep the main
/// actor busy while the save's answer queues.
private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var opened = false
    private var waiter: CheckedContinuation<Void, Never>?

    var isWaiting: Bool { lock.withLock { waiter != nil } }

    func wait() async {
        await withCheckedContinuation { continuation in
            let now = lock.withLock { () -> Bool in
                if opened { return true }
                waiter = continuation
                return false
            }
            if now { continuation.resume() }
        }
    }

    func open() {
        let waiting = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            opened = true
            defer { waiter = nil }
            return waiter
        }
        waiting?.resume()
    }
}

/// True the first time only.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func first() -> Bool { lock.withLock { defer { done = true }; return !done } }
}

/// A test's hold on the sync its closures act on, made after them.
@MainActor
private final class SyncBox {
    var sync: SurfaceSync?
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}
