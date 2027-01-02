import Foundation
import Testing
@testable import TopoCore
import TopoCoreTesting

/// A Thing deleted for good (`docs/things.md`), on devices that share one store. Times are the real
/// clock's, since what was there by the deletion is told by when this disk had it.
@Suite struct ThingDeletionTests {
    let db = InMemoryRecordDatabase()
    var store: MemoryStore { MemoryStore(database: db) }
    let pad = DeviceID("pad")

    private final class Device {
        let folder: URL, id: DeviceID, store: MemoryStore
        var mirror: VaultMirror
        init(_ id: DeviceID, _ store: MemoryStore) throws {
            (self.id, self.store) = (id, store)
            folder = FileManager.default.temporaryDirectory.appendingPathComponent("topo-gone-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            mirror = VaultMirror(directory: folder, store: store, device: id)
        }
        deinit { try? FileManager.default.removeItem(at: folder) }
        /// As the app started again has it.
        func again() { mirror = VaultMirror(directory: folder, store: store, device: id) }
        func write(_ data: Data, _ path: String) throws {
            let url = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        func write(_ text: String, _ path: String) throws { try write(Data(text.utf8), path) }
        func read(_ path: String) -> String? { (try? Data(contentsOf: folder.appendingPathComponent(path))).map { String(decoding: $0, as: UTF8.self) } }
        func has(_ path: String) -> Bool { FileManager.default.fileExists(atPath: folder.appendingPathComponent(path).path) }
        func things() async throws -> [String] {
            let read = try await mirror.texts(under: VaultPath("things")!)
            return Thing.read(read.files, unreadable: read.unreadable, others: read.others, changed: read.changed).map(\.slug)
        }
    }

    private static let about = #"{"title":"Packing","symbol":"suitcase"}"#
    private static let picture = Data([0xFF, 0xD8, 0xFF, 0x00])

    private func make(_ page: String = "<p>old", on device: Device) throws {
        try device.write(Self.about, "things/packing/thing.json")
        try device.write(page, "things/packing/index.html")
    }
    /// Long enough for the next file to be later than a deletion's time, which is to the millisecond.
    private func later() async throws { try await Task.sleep(for: .milliseconds(20)) }
    private func live() async throws -> [String] { try await store.read().ordered.map(\.path.string) }
    private static let said = "things/packing.deleted.json"

    @Test func itGoesFromTheStoreAndEveryDeviceWithAllItHeld() async throws {
        let phone = try Device(phone, store), pad = try Device(pad, store)
        try make(on: phone)
        try phone.write("<p>", "things/other/index.html")
        try await phone.mirror.sync()
        try await pad.mirror.sync()
        for device in [phone, pad] {
            try device.write(Self.picture, "things/packing/pictures/one.jpg")
            try device.write("{}", "things/packing/.agents/agent-a.jsonl")
        }
        try await later()
        #expect(try await phone.mirror.deleteThing("packing"))
        #expect(!phone.has("things/packing"))
        #expect(try await phone.things() == ["other"])
        try await phone.mirror.sync()
        #expect(try await live() == [Self.said, "things/other/index.html"])
        try await pad.mirror.sync()
        #expect(!pad.has("things/packing"))
        #expect(try await pad.things() == ["other"])
        // A second is done, and nothing comes back.
        #expect(try await phone.mirror.deleteThing("packing"))
        for _ in 0..<2 { try await phone.mirror.sync(); try await pad.mirror.sync() }
        #expect(!phone.has("things/packing") && !pad.has("things/packing"))
        #expect(try await live() == [Self.said, "things/other/index.html"])
    }

    /// The store has it as text and the folder as a picture, so it is in no baseline.
    @Test func aFileThatTurnedIntoAPictureDoesNotComeBackAsText() async throws {
        let phone = try Device(phone, store)
        try make(on: phone)
        try phone.write("words", "things/packing/mark.svg")
        try await phone.mirror.sync()
        try phone.write(Self.picture, "things/packing/mark.svg")
        try await phone.mirror.sync()
        try await later()
        #expect(try await phone.mirror.deleteThing("packing"))
        for _ in 0..<2 { try await phone.mirror.sync() }
        #expect(!phone.has("things/packing"))
        #expect(try await live() == [Self.said])
    }

    @Test func aForkLeavesNoCopy() async throws {
        let phone = try Device(phone, store), path = VaultPath("things/packing/data.json")!
        let (one, other) = (try await store.writer(for: pad), try await store.writer(for: hub))
        let empty = try await store.read()
        try await one.write("1", to: path, continuing: empty)
        try await other.write("2", to: path, continuing: empty)
        try make(on: phone)
        try await phone.mirror.sync()
        #expect(try await live().count == 4)
        try await later()
        #expect(try await phone.mirror.deleteThing("packing"))
        for _ in 0..<2 { try await phone.mirror.sync() }
        #expect(!phone.has("things/packing"))
        #expect(try await live() == [Self.said])
    }

    /// An edit the phone had not seen when it deleted, and one made on the other device and not yet sent.
    @Test func anEditFromBeforeItGoesToo() async throws {
        let phone = try Device(phone, store), pad = try Device(pad, store)
        try make(on: phone)
        try await phone.mirror.sync()
        try await pad.mirror.sync()
        try pad.write("7", "things/packing/data.json")
        try await pad.mirror.sync()
        try pad.write("<p>unsent", "things/packing/index.html")
        try await later()
        #expect(try await phone.mirror.deleteThing("packing"))
        try await phone.mirror.sync()
        for _ in 0..<2 { try await pad.mirror.sync(); try await phone.mirror.sync() }
        #expect(!phone.has("things/packing") && !pad.has("things/packing"))
        #expect(try await live() == [Self.said])
    }

    @Test func aDeviceThatLostItsBaselinePutsNothingBack() async throws {
        let phone = try Device(phone, store), pad = try Device(pad, store)
        try make(on: phone)
        try await phone.mirror.sync()
        try await pad.mirror.sync()
        try await later()
        #expect(try await phone.mirror.deleteThing("packing"))
        try await phone.mirror.sync()
        try FileManager.default.removeItem(at: pad.folder.appendingPathComponent(".topo"))
        pad.again()
        try await pad.mirror.sync()
        #expect(!pad.has("things/packing"))
        #expect(try await live() == [Self.said])
    }

    /// The same words in `thing.json` as before, and a picture older than the deletion by its own date.
    @Test func oneMadeUnderTheNameLaterStaysEvenWhereBothWereMissed() async throws {
        let phone = try Device(phone, store), pad = try Device(pad, store)
        try make(on: phone)
        try await phone.mirror.sync()
        try await pad.mirror.sync()
        try pad.write(Self.picture, "things/packing/old.jpg")
        try await later()
        #expect(try await phone.mirror.deleteThing("packing"))
        try await later()
        try make("<p>new", on: phone)
        try phone.write(Self.picture, "things/packing/photo.jpg")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: phone.folder.appendingPathComponent("things/packing/photo.jpg").path)
        for _ in 0..<2 { try await phone.mirror.sync() }
        // Away through both.
        for _ in 0..<2 { try await pad.mirror.sync(); try await phone.mirror.sync() }
        #expect(phone.has("things/packing/photo.jpg"))
        #expect(!pad.has("things/packing/old.jpg"))
        for device in [phone, pad] {
            #expect(try await device.things() == ["packing"])
            #expect(device.read("things/packing/index.html") == "<p>new")
            #expect(device.read("things/packing/thing.json") == Self.about)
        }
        #expect(try await live() == [Self.said, "things/packing/index.html", "things/packing/thing.json"])
        // And it can be deleted in its turn.
        try await later()
        #expect(try await pad.mirror.deleteThing("packing"))
        try await pad.mirror.sync()
        try await phone.mirror.sync()
        #expect(!phone.has("things/packing") && !pad.has("things/packing"))
    }

    /// What an agent that was still at work writes is no Thing, and is not taken: it may be the start of one.
    @Test func whatIsWrittenAfterwardsWithNoPageIsNoThing() async throws {
        let phone = try Device(phone, store)
        try make(on: phone)
        try await phone.mirror.sync()
        try await later()
        #expect(try await phone.mirror.deleteThing("packing"))
        try await later()
        try phone.write("3", "things/packing/data.json")
        try await phone.mirror.sync()
        #expect(try await phone.things() == [])
        #expect(phone.read("things/packing/data.json") == "3")
        try phone.write("<p>", "things/packing/index.html")
        #expect(try await phone.things() == ["packing"])
    }

    /// Cut off once it was said: a folder still whole, as a killed app leaves it.
    @Test func oneCutOffHalfWayIsFinishedByTheNextSync() async throws {
        let phone = try Device(phone, store)
        try make(on: phone)
        try phone.write(Self.picture, "things/packing/one.jpg")
        try await phone.mirror.sync()
        try await later()
        try phone.write(ThingDeletion(slug: "packing", at: .now).text, Self.said)
        phone.again()
        try await phone.mirror.sync()
        #expect(!phone.has("things/packing"))
        #expect(try await live() == [Self.said])
    }

    @Test(arguments: ["", "{", #"{"deleted":"#, #"{"deleted":"yesterday"}"#, #"{"deleted":"2027-01-02T04:00:00.000Z","by":"x"}"#, #"["2027-01-02T04:00:00.000Z"]"#])
    func oneThatCannotBeReadDeletesNothing(text: String) async throws {
        let phone = try Device(phone, store)
        try make(on: phone)
        try await later()
        try phone.write(text, Self.said)
        for _ in 0..<2 { try await phone.mirror.sync() }
        #expect(try await phone.things() == ["packing"])
        #expect(phone.read("things/packing/index.html") == "<p>old")
    }

    /// A clock that is ahead says so of what is not made yet.
    @Test func oneDatedAheadWaits() async throws {
        let phone = try Device(phone, store)
        try make(on: phone)
        try phone.write(ThingDeletion(slug: "packing", at: .now + 3600).text, Self.said)
        try await phone.mirror.sync()
        #expect(try await phone.things() == ["packing"])
    }

    @Test func aLinkInItIsTakenAndNotFollowed() async throws {
        let phone = try Device(phone, store), outside = try Device(pad, store)
        try outside.write("mine", "kept.txt")
        try make(on: phone)
        try FileManager.default.createSymbolicLink(at: phone.folder.appendingPathComponent("things/packing/out"), withDestinationURL: outside.folder)
        try await later()
        #expect(try await phone.mirror.deleteThing("packing"))
        #expect(!phone.has("things/packing"))
        #expect(outside.read("kept.txt") == "mine")
        #expect(try await phone.mirror.deleteThing("../packing") == false)
    }
}
