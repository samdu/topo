import Foundation
import Testing
import TopoCore
import TopoCoreTesting
@testable import TopoMind

/// The slots' files as the hub's tool leaves them, and whether the zone can be reached.
@MainActor
private final class SurfaceRig {
    let db = InMemoryRecordDatabase()
    let folder = FileManager.default.temporaryDirectory.appending(path: "hub-surfaces-\(UUID().uuidString)", directoryHint: .isDirectory)
    var files: [String: HubSurfaceSync.Snapshot] = [:]
    var reachable = true
    /// Run as a pass takes a slot's files: the moment a write can land under a pass.
    var onSnapshot: ((String) -> Void)?
    let hub = "mac-hub"

    var owedFile: URL { folder.appending(path: "_owed.json") }

    func sync(retry: Duration? = nil) -> HubSurfaceSync {
        HubSurfaceSync(records: SurfaceRecords(database: db), runner: hub, owedFile: owedFile,
                       ensureZone: { [self] in
                           guard await MainActor.run(body: { self.reachable }) else {
                               throw RecordDatabaseError.unavailable(underlying: CocoaError(.featureUnsupported))
                           }
                       },
                       snapshot: { [self] slot in
                           let taken = files[slot] ?? .gone
                           onSnapshot?(slot)
                           return taken
                       },
                       now: { Date(timeIntervalSince1970: 1_800_000_000) }, retry: retry)
    }

    func surface(_ slot: String = "weather", revision: Int, runner: String? = nil, images: [String: Data] = [:]) -> SurfaceRecord {
        SurfaceRecord(slot: slot, document: #"{"revision": \#(revision), "version": 1}"#, revision: revision,
                      updated: Date(timeIntervalSince1970: TimeInterval(revision)), runner: runner ?? hub, images: images)
    }

    /// The slot written and owed, as `topo widget set` leaves it.
    func set(_ sync: HubSurfaceSync, _ surface: SurfaceRecord) {
        sync.expect(slot: surface.slot)
        files[surface.slot] = .record(surface)
        sync.changed(slot: surface.slot)
    }

    func read(_ slot: String = "weather") async throws -> SurfaceRecords.Read {
        try await SurfaceRecords(database: db).read(slot: slot)
    }

    /// A save of another device's, over a fresh read of the slot.
    func put(_ surface: SurfaceRecord) async throws {
        let records = SurfaceRecords(database: db)
        try await records.save(surface, over: records.read(slot: surface.slot))
    }
}

/// The hub as a runner of the `Surface` records: it writes as itself, only ever over a slot that
/// holds nothing or holds its own record, under the tag of the read it acts on, and keeps owing
/// what did not land.
@MainActor
@Suite struct HubSurfaceSyncTests {
    @Test func aSetIsSavedAsTheHubsAndOwesNothingAfter() async throws {
        let rig = SurfaceRig()
        let sync = rig.sync()
        let png = Data([0x89, 0x50, 0x4E, 0x47])
        rig.set(sync, rig.surface(revision: 1, images: ["photo": png]))
        #expect(FileManager.default.fileExists(atPath: rig.owedFile.path), "owed before it is sent")
        await sync.flush()
        guard case .live(let saved, _) = try await rig.read() else { Issue.record("no record"); return }
        #expect(saved.runner == rig.hub)
        #expect(saved.revision == 1)
        #expect(saved.images == ["photo": png])
        #expect(sync.owed.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: rig.owedFile.path))
    }

    /// A clear is a tombstone saved under the tag, never a delete.
    @Test func aClearIsATombstone() async throws {
        let rig = SurfaceRig()
        let sync = rig.sync()
        rig.set(sync, rig.surface(revision: 1))
        await sync.flush()
        rig.files["weather"] = nil
        sync.cleared(slot: "weather")
        await sync.flush()
        guard case .cleared(let runner, _) = try await rig.read() else { Issue.record("not a tombstone"); return }
        #expect(runner == rig.hub)
        #expect(sync.owed.isEmpty)
        #expect(await rig.db.writes.count == 2)
    }

    /// The contract with the phone: a record another device saved is that device's, and the hub
    /// never writes over it. The save waits, owed and said to be held; a clear owes nothing there.
    @Test func anotherDevicesRecordIsNeverTouched() async throws {
        let rig = SurfaceRig()
        try await rig.put(rig.surface(revision: 9, runner: "ios-phone"))
        let sync = rig.sync()
        rig.set(sync, rig.surface(revision: 1))
        await sync.flush()
        guard case .live(let kept, _) = try await rig.read() else { Issue.record("the phone's record went"); return }
        #expect(kept.runner == "ios-phone")
        #expect(sync.owed == ["weather": .save])
        #expect(sync.held == ["weather": "ios-phone"])

        rig.files["weather"] = nil
        sync.cleared(slot: "weather")
        await sync.flush()
        #expect(sync.owed.isEmpty)
        #expect(await rig.db.writes.count == 1, "the hub wrote nothing")
    }

    /// A slot whose record another device cleared holds nothing, and the hub's save replaces the
    /// tombstone.
    @Test func aTombstoneIsReplaced() async throws {
        let rig = SurfaceRig()
        try await rig.put(rig.surface(revision: 9, runner: "ios-phone"))
        let records = SurfaceRecords(database: rig.db)
        try await records.clear(slot: "weather", runner: "ios-phone", at: Date(), over: records.read(slot: "weather"))
        let sync = rig.sync()
        rig.set(sync, rig.surface(revision: 1))
        await sync.flush()
        guard case .live(let saved, _) = try await rig.read() else { Issue.record("no record"); return }
        #expect(saved.runner == rig.hub)
        #expect(sync.owed.isEmpty)
    }

    /// A save refused for its tag is read and judged again: a record another device saved in the
    /// meantime stops it, and a tombstone does not.
    @Test func aRefusedSaveIsReadAndJudgedAgain() async throws {
        let rig = SurfaceRig()
        let sync = rig.sync()
        rig.set(sync, rig.surface(revision: 1))
        await sync.flush()

        // Another device's tombstone lands between the hub's read and its save.
        let db = rig.db
        let once = Once()
        await db.setBeforeSave { saved in
            guard saved.first?.string("runner") == "mac-hub", once.first() else { return }
            let records = SurfaceRecords(database: db)
            _ = try? await records.clear(slot: "weather", runner: "ios-phone", at: Date(), over: records.read(slot: "weather"))
        }
        rig.set(sync, rig.surface(revision: 2))
        await sync.flush()
        guard case .live(let saved, _) = try await rig.read() else { Issue.record("no record"); return }
        #expect(saved.revision == 2)
        #expect(saved.runner == rig.hub)
        #expect(sync.owed.isEmpty)

        // Another device's save lands between the hub's read and its save.
        let again = Once()
        await db.setBeforeSave { saved in
            guard saved.first?.string("runner") == "mac-hub", again.first() else { return }
            let records = SurfaceRecords(database: db)
            _ = try? await records.save(SurfaceRecord(slot: "weather", document: "{}", revision: 1, updated: Date(), runner: "ios-phone"),
                                        over: records.read(slot: "weather"))
        }
        rig.set(sync, rig.surface(revision: 3))
        await sync.flush()
        guard case .live(let phone, _) = try await rig.read() else { Issue.record("no record"); return }
        #expect(phone.runner == "ios-phone", "the phone's save stands")
        #expect(sync.owed == ["weather": .save])
        #expect(sync.held == ["weather": "ios-phone"])
    }

    /// A save that cannot be sent stays owed, in the file, and a hub started again sends it.
    @Test func aFailedSaveIsOwedAcrossALaunch() async throws {
        let rig = SurfaceRig()
        rig.reachable = false
        let first = rig.sync()
        rig.set(first, rig.surface(revision: 1))
        await first.flush()
        #expect(first.owed == ["weather": .save])
        #expect(try await rig.read() == .none)

        rig.reachable = true
        let second = rig.sync()
        #expect(second.owed == ["weather": .save])
        await second.flush()
        guard case .live(let saved, _) = try await rig.read() else { Issue.record("no record"); return }
        #expect(saved.revision == 1)
        #expect(second.owed.isEmpty)
    }

    /// A pass that leaves something owed goes again by itself after `retry`.
    @Test func whatIsOwedIsTriedAgainLater() async throws {
        let rig = SurfaceRig()
        rig.reachable = false
        let sync = rig.sync(retry: .milliseconds(50))
        rig.set(sync, rig.surface(revision: 1))
        await sync.flush()
        #expect(sync.owed == ["weather": .save])
        rig.reachable = true
        for _ in 0..<100 where !sync.owed.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(sync.owed.isEmpty)
        #expect(try await rig.read().holds)
    }

    /// The hub's revisions are its own and only go up: a save behind a later one of the hub's
    /// own on the record is not written, and stays owed with the later revision said.
    @Test func anOlderRevisionOfTheHubsOwnIsNotWrittenOver() async throws {
        let rig = SurfaceRig()
        try await rig.put(rig.surface(revision: 5))
        let sync = rig.sync()
        rig.set(sync, rig.surface(revision: 3))
        await sync.flush()
        guard case .live(let kept, _) = try await rig.read() else { Issue.record("no record"); return }
        #expect(kept.revision == 5)
        #expect(sync.owed == ["weather": .save])
        #expect(sync.newer == ["weather": 5])
    }

    /// A document or an image that cannot be read just now leaves the record as it is.
    @Test func anUnreadableSlotIsNeitherSavedNorCleared() async throws {
        let rig = SurfaceRig()
        let sync = rig.sync()
        rig.set(sync, rig.surface(revision: 1))
        await sync.flush()
        rig.files["weather"] = .unreadable
        sync.changed(slot: "weather")
        await sync.flush()
        #expect(sync.owed == ["weather": .save])
        #expect(try await rig.read().holds)
        #expect(await rig.db.writes.count == 1)
    }

    /// A write owed while a pass is under way is not settled by that pass, which goes round again
    /// and sends the files as they are after it.
    @Test func aWriteDuringAPassIsSentByTheNext() async throws {
        let rig = SurfaceRig()
        let sync = rig.sync()
        rig.set(sync, rig.surface(revision: 1))
        var landed = false
        rig.onSnapshot = { slot in
            guard !landed else { return }
            landed = true
            // The next `set` lands as the pass reads the files it is about to send.
            sync.expect(slot: slot)
            rig.files[slot] = .record(rig.surface(revision: 2))
            sync.changed(slot: slot)
        }
        await sync.flush()
        guard case .live(let saved, _) = try await rig.read() else { Issue.record("no record"); return }
        #expect(saved.revision == 2)
        #expect(sync.owed.isEmpty)
    }
}

/// True the first time it is asked, from any task.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var asked = false
    func first() -> Bool {
        lock.withLock {
            defer { asked = true }
            return !asked
        }
    }
}
