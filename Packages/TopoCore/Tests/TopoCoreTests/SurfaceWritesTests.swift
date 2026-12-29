import Foundation
import Testing
import TopoCore
import TopoCoreTesting

/// One device's copy of the slots, as the phone's group or the hub's folder holds them, written
/// to the records by `SurfaceWrites`. A document here is a JSON object whose `toggles` stand for a
/// widget's toggles, so laying parts on the record's document is what the apps do with
/// `WidgetDocument` (`SurfaceStore.target` in `Apps/Shared`).
@MainActor
private final class Device {
    struct Copy {
        var name: String
        var toggles: [String: Bool]
        var revision: Int
        var images: [String: Data] = [:]
    }

    let name: String
    let db: InMemoryRecordDatabase
    var copies: [String: Copy] = [:]
    /// A slot whose copy cannot be read just now.
    var unreadable: Set<String> = []
    var reachable = true
    var kept: [String: SurfaceOwed] = [:]
    /// Keeping what is owed fails while this is set.
    var keepFails = false
    var savedRevisions: [String: Int] = [:]
    lazy var writes = make(owed: [:])

    init(_ name: String, db: InMemoryRecordDatabase) {
        self.name = name
        self.db = db
    }

    func make(owed: [String: SurfaceOwed], retry: Duration? = nil) -> SurfaceWrites {
        SurfaceWrites(records: { [db] in SurfaceRecords(database: db) }, runner: name,
                      ensureZone: { [self] in
                          guard await MainActor.run(body: { self.reachable }) else {
                              throw RecordDatabaseError.unavailable(underlying: CocoaError(.featureUnsupported))
                          }
                      },
                      // The device's role record, as the phone reads it after each read of a slot.
                      mayWrite: { [db, name] in try await DeviceRole.read(DeviceID(name), from: db)?.role != .viewer },
                      compose: { [self] slot, owed, read in compose(slot, owed, read) },
                      owed: owed, keep: { [self] in
                          if keepFails { throw CocoaError(.fileWriteUnknown) }
                          kept = $0
                      },
                      now: { Date(timeIntervalSince1970: 1_800_000_000) }, retry: retry,
                      saved: { [self] slot, revision in savedRevisions[slot] = revision })
    }

    nonisolated static func text(_ copy: Copy) -> String {
        let object: [String: Any] = ["name": copy.name, "toggles": copy.toggles]
        let data = try! JSONSerialization.data(withJSONObject: object, options: .sortedKeys)
        return String(decoding: data, as: UTF8.self)
    }

    nonisolated static func copy(_ text: String, revision: Int) -> Copy? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let name = object["name"] as? String, let toggles = object["toggles"] as? [String: Bool] else { return nil }
        return Copy(name: name, toggles: toggles, revision: revision)
    }

    /// What the apps' compose does: the whole copy, a clear, or the parts laid on the record's
    /// document as it is.
    func compose(_ slot: String, _ owed: SurfaceOwed, _ read: SurfaceRecords.Read) -> SurfaceWrites.Target {
        guard !unreadable.contains(slot) else { return .later }
        switch owed {
        case .clear:
            return .clear
        case .whole:
            guard let copy = copies[slot] else { return .clear }
            return .save(document: Self.text(copy), images: copy.images, revision: copy.revision)
        case .parts(let toggles, let images, _):
            guard case .live(let surface, _) = read, var base = Self.copy(surface.document, revision: surface.revision) else {
                return .settled
            }
            var pictures = surface.images
            let mine = copies[slot]
            for toggle in toggles where base.toggles[toggle] != nil {
                if let on = mine?.toggles[toggle] { base.toggles[toggle] = on }
            }
            for image in images { pictures[image] = mine?.images[image] }
            let document = Self.text(base)
            guard document != surface.document || pictures != surface.images else { return .settled }
            return .save(document: document, images: pictures, revision: 0)
        }
    }

    // As the tools do: owed before the copy is written, then sent.

    func set(_ slot: String, name: String, toggles: [String: Bool] = [:], revision: Int = 0) {
        writes.owe(.whole, slot: slot)
        copies[slot] = Copy(name: name, toggles: toggles, revision: revision, images: copies[slot]?.images ?? [:])
    }

    func tap(_ slot: String, _ toggle: String) {
        writes.owe(.toggle(toggle), slot: slot)
        copies[slot]?.toggles[toggle]?.toggle()
    }

    func image(_ slot: String, _ name: String, _ png: Data) {
        writes.owe(.image(name), slot: slot)
        copies[slot, default: Copy(name: "", toggles: [:], revision: 0)].images[name] = png
    }

    func clear(_ slot: String) {
        writes.owe(.clear, slot: slot)
        copies[slot] = nil
    }

    /// This device's copy made the record's, as a follower keeps it.
    func follow(_ slot: String) async throws {
        guard case .live(let surface, _) = try await SurfaceRecords(database: db).read(slot: slot) else { copies[slot] = nil; return }
        var copy = try #require(Self.copy(surface.document, revision: surface.revision))
        copy.images = surface.images
        copies[slot] = copy
    }
}

private func read(_ db: InMemoryRecordDatabase, _ slot: String = "lamps") async throws -> SurfaceRecords.Read {
    try await SurfaceRecords(database: db).read(slot: slot)
}

private func live(_ db: InMemoryRecordDatabase, _ slot: String = "lamps") async throws -> SurfaceRecord? {
    guard case .live(let surface, _) = try await read(db, slot) else { return nil }
    return surface
}

private func toggles(_ surface: SurfaceRecord?) -> [String: Bool]? {
    surface.flatMap { Device.copy($0.document, revision: $0.revision)?.toggles }
}

/// The slots belong to the person: any device writes any slot over a fresh read under its tag,
/// a refused tag is read and written again, the revision is the record's, and `runner` decides
/// nothing.
@MainActor
@Suite struct SurfaceWritesTests {
    let db = InMemoryRecordDatabase()

    @Test func aSetIsSavedAtTheSlotsNextRevisionAndOwesNothingAfter() async throws {
        let phone = Device("ios-phone", db: db)
        phone.set("lamps", name: "first", revision: 1)
        #expect(phone.kept == ["lamps": .whole], "owed before it is sent")
        await phone.writes.flush()
        let saved = try #require(try await live(db))
        #expect(saved.revision == 1)
        #expect(saved.runner == "ios-phone")
        #expect(phone.writes.owed.isEmpty)
        #expect(phone.kept.isEmpty)
        #expect(phone.savedRevisions == ["lamps": 1])

        // The next write is past the record's, whoever wrote it.
        let hub = Device("mac-hub", db: db)
        hub.set("lamps", name: "second")
        await hub.writes.flush()
        let next = try #require(try await live(db))
        #expect(next.revision == 2)
        #expect(next.runner == "mac-hub")
    }

    /// No device refuses another's write: the hub writes over the phone's record, and the phone
    /// over the hub's, each at the record's revision + 1.
    @Test func anyDeviceWritesAnySlot() async throws {
        let phone = Device("ios-phone", db: db)
        let hub = Device("mac-hub", db: db)
        phone.set("lamps", name: "phone's")
        await phone.writes.flush()
        hub.set("lamps", name: "hub's")
        await hub.writes.flush()
        #expect(try await live(db)?.runner == "mac-hub")
        phone.set("lamps", name: "phone's again")
        await phone.writes.flush()
        let last = try #require(try await live(db))
        #expect(last.runner == "ios-phone")
        #expect(last.revision == 3)
        #expect(Device.copy(last.document, revision: 0)?.name == "phone's again")
        #expect(phone.writes.owed.isEmpty && hub.writes.owed.isEmpty)
    }

    /// Two `set`s racing: the hub saves in the gap between the phone's read and its save. The
    /// phone's save is refused for its tag, read again and made over the hub's record: the later
    /// write wins, at the revision after the hub's, and nothing was written over unread.
    @Test func twoSetsRacingTheLaterWinsAtTheNextRevision() async throws {
        let phone = Device("ios-phone", db: db)
        let hub = Device("mac-hub", db: db)
        phone.set("lamps", name: "first")
        await phone.writes.flush()

        let once = Once()
        await db.setBeforeSave { saved in
            guard saved.first?.string("runner") == "ios-phone", once.first() else { return }
            await MainActor.run { hub.set("lamps", name: "hub's") }
            await hub.writes.flush()
        }
        phone.set("lamps", name: "phone's")
        await phone.writes.flush()
        await db.setBeforeSave(nil)

        let last = try #require(try await live(db))
        #expect(Device.copy(last.document, revision: 0)?.name == "phone's")
        #expect(last.runner == "ios-phone")
        #expect(last.revision == 3, "1 the first, 2 the hub's, 3 the phone's made again over it")
        let writes = await db.writes
        #expect(writes.compactMap { $0.string("runner") } == ["ios-phone", "mac-hub", "ios-phone"],
                "the refused save wrote nothing")
        #expect(phone.writes.owed.isEmpty)
    }

    /// Two toggles' taps racing on two devices: each is laid on the record's document as it is,
    /// so the one refused for its tag is made again over the other's, and both states stand.
    @Test func twoTogglesRacingAreBothKept() async throws {
        let hub = Device("mac-hub", db: db)
        hub.set("lamps", name: "lamps", toggles: ["desk": false, "hall": false])
        await hub.writes.flush()
        let phone = Device("ios-phone", db: db)
        let pad = Device("ipad-pad", db: db)
        try await phone.follow("lamps")
        try await pad.follow("lamps")

        let once = Once()
        await db.setBeforeSave { saved in
            guard saved.first?.string("runner") == "ios-phone", once.first() else { return }
            await MainActor.run { pad.tap("lamps", "hall") }
            await pad.writes.flush()
        }
        phone.tap("lamps", "desk")
        await phone.writes.flush()
        await db.setBeforeSave(nil)

        let last = try #require(try await live(db))
        #expect(toggles(last) == ["desk": true, "hall": true])
        #expect(last.revision == 3)
        #expect(phone.writes.owed.isEmpty && pad.writes.owed.isEmpty)
    }

    /// A toggle's tap on a slot another device wrote: the phone saves the hub's document with
    /// the toggle's new state, as the slot's next revision, and the hub's next `set` lands over it.
    @Test func aToggleOnASlotAnotherDeviceWroteIsSavedAndTheNextSetLands() async throws {
        let hub = Device("mac-hub", db: db)
        hub.set("lamps", name: "hub's", toggles: ["desk": false])
        await hub.writes.flush()
        let phone = Device("ios-phone", db: db)
        try await phone.follow("lamps")

        phone.tap("lamps", "desk")
        await phone.writes.flush()
        let tapped = try #require(try await live(db))
        #expect(toggles(tapped) == ["desk": true])
        #expect(Device.copy(tapped.document, revision: 0)?.name == "hub's")
        #expect(tapped.revision == 2)
        #expect(tapped.runner == "ios-phone")

        hub.set("lamps", name: "hub's again", toggles: ["desk": true])
        await hub.writes.flush()
        let set = try #require(try await live(db))
        #expect(Device.copy(set.document, revision: 0)?.name == "hub's again")
        #expect(set.revision == 3)
        #expect(hub.writes.owed.isEmpty, "the hub's set was not held back by the phone's tap")
    }

    /// A tap drawn from an older design is laid on the record's newer one, which keeps
    /// everything the tap did not change.
    @Test func aToggleIsLaidOnTheRecordsNewerDocument() async throws {
        let phone = Device("ios-phone", db: db)
        phone.set("lamps", name: "old", toggles: ["desk": false])
        await phone.writes.flush()
        let hub = Device("mac-hub", db: db)
        hub.set("lamps", name: "new", toggles: ["desk": false, "hall": true])
        await hub.writes.flush()

        phone.tap("lamps", "desk")
        await phone.writes.flush()
        let last = try #require(try await live(db))
        #expect(Device.copy(last.document, revision: 0)?.name == "new")
        #expect(toggles(last) == ["desk": true, "hall": true])
    }

    /// Parts with nothing to go on write nothing and owe nothing: a slot cleared since, or a
    /// toggle the record's document no longer has.
    @Test func partsWithNothingToGoOnAreSettled() async throws {
        let phone = Device("ios-phone", db: db)
        phone.set("lamps", name: "lamps", toggles: ["desk": false])
        await phone.writes.flush()
        let hub = Device("mac-hub", db: db)
        hub.set("lamps", name: "no toggles")
        await hub.writes.flush()
        var writes = await db.writes.count
        phone.tap("lamps", "desk")
        await phone.writes.flush()
        #expect(await db.writes.count == writes)
        #expect(phone.writes.owed.isEmpty)

        hub.clear("lamps")
        await hub.writes.flush()
        writes = await db.writes.count
        phone.image("lamps", "sky", Data([1]))
        await phone.writes.flush()
        #expect(await db.writes.count == writes, "an image put nothing back on a cleared slot")
        guard case .cleared = try await read(db) else { Issue.record("the slot came back"); return }
        #expect(phone.writes.owed.isEmpty)
    }

    /// An image is a part too: laid on the record's slot, the record's other images kept.
    @Test func anImageKeepsTheRecordsOtherImages() async throws {
        let hub = Device("mac-hub", db: db)
        hub.set("lamps", name: "lamps")
        hub.image("lamps", "sky", Data([1]))
        await hub.writes.flush()
        #expect(try await live(db)?.images == ["sky": Data([1])])
        let phone = Device("ios-phone", db: db)
        phone.copies["lamps"] = Device.Copy(name: "stale", toggles: [:], revision: 1)
        phone.image("lamps", "sea", Data([2]))
        await phone.writes.flush()
        let last = try #require(try await live(db))
        #expect(last.images == ["sky": Data([1]), "sea": Data([2])])
        #expect(Device.copy(last.document, revision: 0)?.name == "lamps", "an image changed only the image")
    }

    /// The takeover: the old primary's owed save reads the slot, the new primary saves in the
    /// gap and the old one's login ends with the takeover. The old one's save is refused for its
    /// tag, and nothing of the ended login is sent after: the new primary's record stands, with
    /// no device owning either.
    @Test func aStaleExPrimarysWriteLosesToTheTagCheck() async throws {
        let old = Device("ios-old", db: db)
        old.set("lamps", name: "old primary's")
        await old.writes.flush()
        let new = Device("ios-new", db: db)

        let once = Once()
        await db.setBeforeSave { saved in
            guard saved.first?.string("runner") == "ios-old", once.first() else { return }
            await MainActor.run {
                new.set("lamps", name: "new primary's")
                old.writes.forget()
            }
            await new.writes.flush()
        }
        old.set("lamps", name: "old primary's, late")
        await old.writes.flush()
        await db.setBeforeSave(nil)

        let last = try #require(try await live(db))
        #expect(Device.copy(last.document, revision: 0)?.name == "new primary's")
        #expect(last.runner == "ios-new")
        let writes = await db.writes
        #expect(writes.compactMap { $0.string("runner") } == ["ios-old", "ios-new"])
        #expect(old.writes.owed.isEmpty)
    }

    /// Without the takeover ending its login, a device that lost the tag check is not stale:
    /// it read the new primary's record and wrote over it, which is the last write winning.
    @Test func aRefusedWriteIsMadeAgainOverWhatItNowReads() async throws {
        let one = Device("ios-one", db: db)
        let two = Device("ios-two", db: db)
        one.set("lamps", name: "one's")
        await one.writes.flush()
        let once = Once()
        await db.setBeforeSave { saved in
            guard saved.first?.string("runner") == "ios-one", once.first() else { return }
            await MainActor.run { two.clear("lamps") }
            await two.writes.flush()
        }
        one.set("lamps", name: "one's again")
        await one.writes.flush()
        await db.setBeforeSave(nil)
        let last = try #require(try await live(db))
        #expect(Device.copy(last.document, revision: 0)?.name == "one's again")
        #expect(last.revision == 3, "past the tombstone's revision")
    }

    /// A clear is a tombstone at the slot's next revision; a set after it goes on from there.
    @Test func aClearIsATombstoneAndTheRevisionGoesOn() async throws {
        let phone = Device("ios-phone", db: db)
        phone.set("lamps", name: "one")
        await phone.writes.flush()
        let hub = Device("mac-hub", db: db)
        hub.clear("lamps")
        await hub.writes.flush()
        guard case .cleared(let runner, _) = try await read(db) else { Issue.record("not a tombstone"); return }
        #expect(runner == "mac-hub")
        #expect(try await read(db).revision == 2)
        phone.set("lamps", name: "two")
        await phone.writes.flush()
        #expect(try await live(db)?.revision == 3)
    }

    /// A writer whose own revision for the slot is past the record's (a phone keeps its own above
    /// an earlier login's) saves at its own, so its copy and the record agree.
    @Test func aWritersOwnHigherRevisionIsTheRecords() async throws {
        let phone = Device("ios-phone", db: db)
        phone.set("lamps", name: "one", revision: 40)
        await phone.writes.flush()
        #expect(try await live(db)?.revision == 40)
        #expect(phone.savedRevisions == ["lamps": 40])
    }

    /// A save sends the whole slot or nothing: a copy that cannot be read now leaves it owed, and
    /// a whole save owed for a slot with no copy clears the record.
    @Test func anUnreadableCopyIsOwedAndAGoneOneClears() async throws {
        let phone = Device("ios-phone", db: db)
        phone.set("lamps", name: "one")
        await phone.writes.flush()
        phone.unreadable = ["lamps"]
        phone.set("lamps", name: "two")
        await phone.writes.flush()
        #expect(phone.writes.owed == ["lamps": .whole])
        #expect(try await live(db)?.revision == 1)
        phone.unreadable = []
        phone.copies["lamps"] = nil
        await phone.writes.flush()
        guard case .cleared = try await read(db) else { Issue.record("the gone copy left the record"); return }
        #expect(phone.writes.owed.isEmpty)
    }

    /// Each write says in the `cloud` log what became of its slot, by name and revision, and
    /// nothing the slot holds.
    @Test func eachWriteSaysWhatBecameOfItsSlot() async throws {
        let phone = Device("ios-phone", db: db)
        phone.set("lamps", name: "private words", toggles: ["desk": false])
        await phone.writes.flush()
        #expect(phone.writes.said.last == "surfaces: lamps saved at revision 1")

        phone.reachable = false
        phone.set("agenda", name: "private words")
        phone.set("lamps", name: "private words")
        await phone.writes.flush()
        #expect(phone.writes.said.last?.hasSuffix("still owed: agenda, lamps") == true, "the zone's failure named no slot")
        phone.reachable = true

        phone.unreadable = ["agenda"]
        await phone.writes.flush()
        #expect(phone.writes.said.contains("surfaces: agenda not written: this device's copy cannot be read just now; still owed"))
        phone.unreadable = []
        await phone.writes.flush()

        let hub = Device("mac-hub", db: db)
        hub.set("lamps", name: "no toggles")
        await hub.writes.flush()
        phone.tap("lamps", "desk")
        await phone.writes.flush()
        #expect(phone.writes.said.last?.hasPrefix("surfaces: lamps settled: the record at revision 3") == true,
                "a settled write said nothing at the default level")

        phone.clear("lamps")
        await phone.writes.flush()
        #expect(phone.writes.said.last == "surfaces: lamps cleared at revision 4")
        #expect(!(phone.writes.said + hub.writes.said).contains { $0.contains("private words") || $0.contains("desk") },
                "a line held what a slot holds")
    }

    /// What is owed is kept before the write, outlives the process, and is sent by the next one;
    /// unreachable, it stays owed and the retry sends it.
    @Test func whatIsOwedOutlivesTheProcessAndIsRetried() async throws {
        let phone = Device("ios-phone", db: db)
        phone.reachable = false
        phone.set("lamps", name: "one")
        await phone.writes.flush()
        #expect(phone.kept == ["lamps": .whole])
        #expect(try await read(db) == .none)

        let relaunched = phone.make(owed: SurfaceWrites.decode(SurfaceWrites.encode(phone.kept)), retry: .milliseconds(50))
        await relaunched.flush()
        #expect(relaunched.owed == ["lamps": .whole])
        phone.reachable = true
        for _ in 0..<100 where !relaunched.owed.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(relaunched.owed.isEmpty, "the retry sent it")
        #expect(try await live(db)?.runner == "ios-phone")
    }

    /// A write owed while a pass runs is not settled away by it: the loop goes round again.
    @Test func aWriteDuringAPassIsSent() async throws {
        let phone = Device("ios-phone", db: db)
        phone.set("lamps", name: "one")
        var landed = false
        phone.writes.afterPass = {
            guard !landed else { return }
            landed = true
            phone.set("lamps", name: "two")
        }
        await phone.writes.flush()
        #expect(Device.copy(try #require(try await live(db)).document, revision: 0)?.name == "two")
        #expect(phone.writes.owed.isEmpty)
    }


    /// A save that landed is never sent again. The phone's set of `lamps` lands while something
    /// else is owed (a set of `desk`, owed as the save is made), and the hub sets `lamps` before
    /// the phone's next pass: that pass sends `desk` alone, and the hub's later write stands.
    @Test func aSaveThatLandedIsNotSentAgainOverALaterWrite() async throws {
        let phone = Device("ios-phone", db: db)
        let hub = Device("mac-hub", db: db)
        let saves = Counter()
        await db.setBeforeSave { saved in
            guard saved.first?.string("runner") == "ios-phone" else { return }
            switch saves.next() {
            case 1: await MainActor.run { phone.set("desk", name: "desk") }
            case 2:
                await MainActor.run { hub.set("lamps", name: "hub's") }
                await hub.writes.flush()
            default: break
            }
        }
        phone.set("lamps", name: "phone's")
        await phone.writes.flush()
        await db.setBeforeSave(nil)

        let lamps = try #require(try await live(db))
        #expect(Device.copy(lamps.document, revision: 0)?.name == "hub's", "the hub's later set stands")
        #expect(lamps.runner == "mac-hub")
        #expect(lamps.revision == 2)
        #expect(try await live(db, "desk")?.runner == "ios-phone")
        #expect(phone.writes.owed.isEmpty)
        let phones = await db.writes.filter { $0.string("runner") == "ios-phone" }.count
        #expect(phones == 2, "lamps once and desk once")
    }

    /// What is owed while a save is on its way is all that is owed once it lands: a tap made while
    /// the phone's set was out is laid on the record as the hub left it after, not sent as the
    /// whole slot over the hub's set.
    @Test func aTapOwedWhileASaveWasOutIsLaidOnTheLaterWrite() async throws {
        let phone = Device("ios-phone", db: db)
        let hub = Device("mac-hub", db: db)
        let saves = Counter()
        await db.setBeforeSave { saved in
            guard saved.first?.string("runner") == "ios-phone" else { return }
            switch saves.next() {
            case 1:
                await MainActor.run {
                    phone.tap("lamps", "desk")
                    phone.set("hall", name: "hall")
                }
            case 2:
                await MainActor.run { hub.set("lamps", name: "hub's", toggles: ["desk": false, "porch": true]) }
                await hub.writes.flush()
            default: break
            }
        }
        phone.set("lamps", name: "phone's", toggles: ["desk": false])
        await phone.writes.flush()
        await db.setBeforeSave(nil)

        let lamps = try #require(try await live(db))
        #expect(Device.copy(lamps.document, revision: 0)?.name == "hub's", "the hub's design stands")
        #expect(toggles(lamps) == ["desk": true, "porch": true], "the tap is laid on it")
        #expect(lamps.runner == "ios-phone")
        #expect(lamps.revision == 3)
        #expect(phone.writes.owed.isEmpty)
    }

    /// A slot about to be written sends nothing until the write is made, and a write that was not
    /// made owes what the slot owed before it: the copy it would have replaced is never sent as
    /// the whole slot.
    @Test func aWriteExpectedSendsNothingAndOneNotMadeIsTakenBack() async throws {
        let phone = Device("ios-phone", db: db)
        let hub = Device("mac-hub", db: db)
        phone.copies["lamps"] = .init(name: "phone's old", toggles: [:], revision: 1)
        hub.set("lamps", name: "hub's")
        await hub.writes.flush()

        try phone.writes.expect(.whole, slot: "lamps")
        #expect(phone.kept == ["lamps": .whole], "owed before the write, so a process ended between them still owes it")
        await phone.writes.flush()
        #expect(try await live(db)?.runner == "mac-hub", "nothing is sent while the write is expected")
        phone.writes.unexpect(slot: "lamps")
        #expect(phone.writes.owed.isEmpty)
        #expect(phone.kept.isEmpty)
        await phone.writes.flush()
        #expect(try await live(db)?.runner == "mac-hub", "the old copy is never sent")

        // Expected and then made: sent.
        try phone.writes.expect(.whole, slot: "lamps")
        phone.copies["lamps"] = .init(name: "phone's new", toggles: [:], revision: 0)
        phone.writes.owe(.whole, slot: "lamps")
        phone.writes.unexpect(slot: "lamps")
        #expect(phone.writes.owed == ["lamps": .whole], "a write made is not taken back")
        await phone.writes.flush()
        #expect(Device.copy(try #require(try await live(db)).document, revision: 0)?.name == "phone's new")
    }

    /// A slot's mark moves with every write this device owes it and every save of it that lands,
    /// which is how a follower knows its read may be older than this device's own write.
    @Test func aSlotsMarkMovesAtEachWriteAndEachLanding() async throws {
        let phone = Device("ios-phone", db: db)
        #expect(phone.writes.mark("lamps") == 0)
        phone.set("lamps", name: "one")
        let owed = phone.writes.mark("lamps")
        #expect(owed > 0)
        await phone.writes.flush()
        #expect(phone.writes.mark("lamps") > owed, "the landing moves it")
        #expect(phone.writes.allMarks["lamps"] == phone.writes.mark("lamps"))
        #expect(phone.writes.mark("desk") == 0)
    }


    /// A phone a takeover demoted, whose login has not ended yet, writes nothing over what the new
    /// primary wrote: its role record, read after the slot's record, says viewer. Its write stays
    /// owed until the login ends and drops it.
    @Test func aDemotedPhoneWritesNothingOverTheNewPrimarys() async throws {
        let old = Device("ios-old", db: db)
        let new = Device("ios-new", db: db)
        old.reachable = false
        old.set("lamps", name: "old's")
        await old.writes.flush()
        // The takeover: the old phone's role record first, then the new primary's write.
        _ = try await db.save([DeviceRole(device: DeviceID("ios-old"), role: .viewer, setBy: DeviceID("ios-new"),
                                          at: Date()).record(over: db)])
        new.set("lamps", name: "new's")
        await new.writes.flush()
        old.reachable = true
        await old.writes.flush()
        #expect(Device.copy(try #require(try await live(db)).document, revision: 0)?.name == "new's")
        #expect(old.writes.owed == ["lamps": .whole], "kept until its login ends")

        // A takeover landing between the old phone's read and its save: refused for its tag, and
        // read again with the role.
        let older = Device("ios-older", db: db)
        older.set("lamps", name: "older's")
        let once = Once()
        await db.setBeforeSave { saved in
            guard saved.first?.string("runner") == "ios-older", once.first() else { return }
            _ = try? await db.save([DeviceRole(device: DeviceID("ios-older"), role: .viewer, setBy: DeviceID("ios-new"),
                                               at: Date()).record(over: db)])
            await MainActor.run { new.set("lamps", name: "new's again") }
            await new.writes.flush()
        }
        await older.writes.flush()
        await db.setBeforeSave(nil)
        #expect(Device.copy(try #require(try await live(db)).document, revision: 0)?.name == "new's again")
    }

    /// A write expected while an earlier save was out, and then not made, owes what was owed after
    /// that save was made, though the landing moved the slot's mark: nothing of the old copy is
    /// sent over another device's later write.
    @Test func aWriteNotMadeIsTakenBackAcrossALanding() async throws {
        let phone = Device("ios-phone", db: db)
        let hub = Device("mac-hub", db: db)
        phone.set("lamps", name: "phone's")
        let once = Once()
        await db.setBeforeSave { saved in
            guard saved.first?.string("runner") == "ios-phone", once.first() else { return }
            try? await MainActor.run { try phone.writes.expect(.whole, slot: "lamps") }
        }
        await phone.writes.flush()
        await db.setBeforeSave(nil)
        #expect(phone.writes.owed == ["lamps": .whole], "the expected write is owed")
        phone.writes.unexpect(slot: "lamps")
        #expect(phone.writes.owed.isEmpty, "the write not made is still owed")
        hub.set("lamps", name: "hub's")
        await hub.writes.flush()
        await phone.writes.flush()
        #expect(Device.copy(try #require(try await live(db)).document, revision: 0)?.name == "hub's")
    }

    /// What is owed that cannot be kept: an expected write is refused and owes nothing more, and
    /// anything else is kept again at the next pass.
    @Test func whatCannotBeKeptRefusesTheWriteOrIsKeptAgain() async throws {
        let phone = Device("ios-phone", db: db)
        phone.keepFails = true
        #expect(throws: (any Error).self) { try phone.writes.expect(.whole, slot: "lamps") }
        #expect(phone.writes.owed.isEmpty)
        #expect(phone.kept.isEmpty)

        phone.reachable = false
        phone.set("lamps", name: "phone's")
        #expect(phone.writes.owed == ["lamps": .whole])
        #expect(phone.kept.isEmpty, "the keep failed")
        phone.keepFails = false
        await phone.writes.flush()
        #expect(phone.kept == ["lamps": .whole], "kept again at the next pass")

        // A keep that fails once a save has landed is made again by the retry, though nothing is
        // owed any more: a relaunch must not find the landed write still owed.
        let hub = Device("mac-hub", db: db)
        hub.writes = hub.make(owed: [:], retry: .milliseconds(20))
        hub.set("desk", name: "hub's")
        #expect(hub.kept == ["desk": .whole])
        hub.keepFails = true
        await hub.writes.flush()
        #expect(hub.writes.owed.isEmpty)
        #expect(hub.kept == ["desk": .whole], "the landing's keep failed")
        hub.keepFails = false
        for _ in 0..<100 where !hub.kept.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(hub.kept.isEmpty, "the retry kept what is owed again")
    }

    /// Parts gather; a whole slot or a clear stands for what came before; parts over a clear
    /// not yet sent are the whole slot. The earlier form of the owed list is read.
    @Test func whatIsOwedGathers() {
        let desk = SurfaceOwed.toggle("desk")
        #expect(desk.then(.image("sky")) == .parts(toggles: ["desk"], images: ["sky"]))
        #expect(desk.then(.whole) == .whole)
        #expect(SurfaceOwed.whole.then(desk) == .whole)
        #expect(desk.then(.clear) == .clear)
        #expect(SurfaceOwed.clear.then(.image("sky")) == .whole)
        #expect(SurfaceWrites.decode(["a": "save", "b": "delete", "c": "clear", "d": "?"]) == ["a": .whole, "b": .clear, "c": .clear])
        let data = try! JSONEncoder().encode(["a": "save"])
        #expect(SurfaceWrites.decode(data) == ["a": .whole])
        let owed: [String: SurfaceOwed] = ["a": desk, "b": .clear]
        #expect(SurfaceWrites.decode(SurfaceWrites.encode(owed)) == owed)
    }

    /// A poll owed gathers with the other parts and is the slot as a whole over a clear, as they
    /// are. What an earlier build kept, parts with no `poll` and the cases with none, reads as it
    /// was, and parts with no poll are kept in that shape, so an earlier build reads them back.
    @Test func aPollOwedGathersAndAnEarlierBuildsPartsStillRead() throws {
        #expect(SurfaceOwed.toggle("desk").then(.poll) == .parts(toggles: ["desk"], images: [], poll: true))
        #expect(SurfaceOwed.poll.then(.image("sky")) == .parts(toggles: [], images: ["sky"], poll: true))
        #expect(SurfaceOwed.clear.then(.poll) == .whole)
        #expect(SurfaceOwed.poll.then(.whole) == .whole)
        let earlier = Data(#"{"a": {"parts": {"toggles": ["desk"], "images": ["sky"]}}, "b": {"whole": {}}, "c": {"clear": {}}}"#.utf8)
        #expect(SurfaceWrites.decode(earlier) == ["a": .parts(toggles: ["desk"], images: ["sky"]), "b": .whole, "c": .clear])
        let kept = try #require(SurfaceWrites.encode(["a": .toggle("desk"), "p": .poll]))
        let object = try #require(try JSONSerialization.jsonObject(with: kept) as? [String: [String: [String: Any]]])
        #expect(Set(object["a"]?["parts"]?.keys.map { $0 } ?? []) == ["toggles", "images"])
        #expect(object["p"]?["parts"]?["poll"] as? Bool == true)
        #expect(SurfaceWrites.decode(kept) == ["a": .toggle("desk"), "p": .poll])
    }
}

/// Counts from 1, from any task.
private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int { lock.withLock { count += 1; return count } }
}

/// True the first time only, from any task.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func first() -> Bool { lock.withLock { defer { done = true }; return !done } }
}
