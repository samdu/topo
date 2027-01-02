import Foundation
import Testing
@testable import TopoCore
import TopoCoreTesting

/// A Thing deleted for good (`docs/things.md`), on devices that share one store. No test
/// waits between two steps, since no clock says which Thing a file is of.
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
    private func live() async throws -> [String] { try await store.read().ordered.map(\.path.string).sorted() }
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
        #expect(try await phone.mirror.deleteThing("packing"))
        #expect(!phone.has("things/packing"))
        #expect(try await phone.things() == ["other"])
        try await phone.mirror.sync()
        #expect(try await live() == ["things/other/index.html", Self.said])
        try await pad.mirror.sync()
        #expect(!pad.has("things/packing"))
        #expect(try await pad.things() == ["other"])
        // A second is done, and nothing comes back.
        #expect(try await phone.mirror.deleteThing("packing"))
        for _ in 0..<2 { try await phone.mirror.sync(); try await pad.mirror.sync() }
        #expect(!phone.has("things/packing") && !pad.has("things/packing"))
        #expect(try await live() == ["things/other/index.html", Self.said])
    }

    /// The store has it as text and the folder as a picture, so it is in no baseline.
    @Test func aFileThatTurnedIntoAPictureDoesNotComeBackAsText() async throws {
        let phone = try Device(phone, store)
        try make(on: phone)
        try phone.write("words", "things/packing/mark.svg")
        try await phone.mirror.sync()
        try phone.write(Self.picture, "things/packing/mark.svg")
        try await phone.mirror.sync()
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
        #expect(try await phone.mirror.deleteThing("packing"))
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
        #expect(try await live() == [Self.said, "things/packing/index.html", "things/packing/thing.json"].sorted())
        // And it can be deleted in its turn.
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
        #expect(try await phone.mirror.deleteThing("packing"))
        try phone.write("3", "things/packing/data.json")
        try await phone.mirror.sync()
        #expect(try await phone.things() == [])
        #expect(phone.read("things/packing/data.json") == "3")
        try phone.write("<p>", "things/packing/index.html")
        #expect(try await phone.things() == ["packing"])
    }

    /// Cut off between the folder's going and its being said, and a new one begun before the next pass.
    @Test func oneCutOffHalfWayIsFinishedByTheNextSync() async throws {
        let phone = try Device(phone, store), pad = try Device(pad, store)
        try make(on: phone)
        try await phone.mirror.sync()
        try await pad.mirror.sync()
        let text = ThingDeletion(at: .now).text
        try phone.write(text, "things/packing/.topo-deleting")
        try FileManager.default.moveItem(at: phone.folder.appendingPathComponent("things/packing"), to: phone.folder.appendingPathComponent("things/.topo-gone-packing-\(UUID().uuidString)"))
        try make("<p>new", on: phone)
        phone.again()
        for _ in 0..<2 { try await phone.mirror.sync(); try await pad.mirror.sync() }
        for device in [phone, pad] {
            #expect(device.read(Self.said) == text)
            #expect(device.read("things/packing/index.html") == "<p>new")
            #expect(device.read("things/packing/thing.json") == Self.about)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: phone.folder.appendingPathComponent("things").path).sorted() == ["packing", "packing.deleted.json"])
    }

    /// Made beside the old one and renamed into its place, so its files are older than the deletion.
    @Test func oneRenamedIntoItsPlaceStays() async throws {
        let phone = try Device(phone, store), pad = try Device(pad, store)
        try make(on: phone)
        for (name, text) in [("thing.json", Self.about), ("index.html", "<p>new")] { try phone.write(text, "things/packing-v2/\(name)") }
        try phone.write(Self.picture, "things/packing-v2/one.jpg")
        try await phone.mirror.sync()
        try await pad.mirror.sync()
        #expect(try await phone.mirror.deleteThing("packing"))
        try FileManager.default.moveItem(at: phone.folder.appendingPathComponent("things/packing-v2"), to: phone.folder.appendingPathComponent("things/packing"))
        for _ in 0..<2 { try await phone.mirror.sync(); try await pad.mirror.sync() }
        for device in [phone, pad] {
            #expect(try await device.things() == ["packing"])
            #expect(device.read("things/packing/index.html") == "<p>new")
        }
        #expect(phone.has("things/packing/one.jpg"))
    }

    /// The edit reached the store after the deletion was made and before it did.
    @Test func anEditSentBeforeTheDeletionArrivesGoesToo() async throws {
        let phone = try Device(phone, store), pad = try Device(pad, store)
        try make(on: phone)
        try await phone.mirror.sync()
        try await pad.mirror.sync()
        try pad.write("<p>offline", "things/packing/index.html")
        try pad.write("7", "things/packing/data.json")
        #expect(try await phone.mirror.deleteThing("packing"))
        try await pad.mirror.sync()
        for _ in 0..<2 { try await phone.mirror.sync(); try await pad.mirror.sync() }
        #expect(!phone.has("things/packing") && !pad.has("things/packing"))
        #expect(try await live() == [Self.said])
    }

    /// Both deleted it with no network, and one made another. Neither takes that away.
    @Test func twoDeletionsMadeApartAreOfOneThing() async throws {
        let phone = try Device(phone, store), pad = try Device(pad, store)
        try make(on: phone)
        try await phone.mirror.sync()
        try await pad.mirror.sync()
        #expect(try await phone.mirror.deleteThing("packing"))
        #expect(try await pad.mirror.deleteThing("packing"))
        try make("<p>new", on: phone)
        for _ in 0..<3 { try await phone.mirror.sync(); try await pad.mirror.sync() }
        for device in [phone, pad] {
            #expect(try await device.things() == ["packing"])
            #expect(device.read("things/packing/index.html") == "<p>new")
        }
        #expect(try await live() == [Self.said, "things/packing/index.html", "things/packing/thing.json"].sorted())
        // And the next deletion is a later one.
        #expect(try await pad.mirror.deleteThing("packing"))
        for _ in 0..<2 { try await pad.mirror.sync(); try await phone.mirror.sync() }
        #expect(!phone.has("things/packing") && !pad.has("things/packing"))
        #expect(try await live() == [Self.said])
    }

    /// The guest can make a folder nobody may write in. The rest of the vault goes on syncing.
    @Test func aFolderThatMayNotBeWrittenInGoes() async throws {
        let phone = try Device(phone, store)
        try make(on: phone)
        try phone.write("x", "things/packing/shut/one.txt")
        try await phone.mirror.sync()
        let shut = phone.folder.appendingPathComponent("things/packing/shut").path
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: shut)
        #expect(try await phone.mirror.deleteThing("packing"))
        try phone.write("after", "note.md")
        try await phone.mirror.sync()
        #expect(try await live() == ["note.md", Self.said])
        #expect(try FileManager.default.contentsOfDirectory(atPath: phone.folder.appendingPathComponent("things").path) == ["packing.deleted.json"])
    }

    @Test(arguments: ["", "{", #"{"deleted":"#, #"{"deleted":"2027-01-02T04:00:00.000Z"}"#, #"{"deleted":"2027-01-02T04:00:00.000Z","id":"1"}"#,
                      #"{"deleted":"yesterday","id":"5DA3F16A-EBA5-404F-AC9E-B2BF800ACC80"}"#, #"["2027-01-02T04:00:00.000Z"]"#])
    func oneThatCannotBeReadDeletesNothing(text: String) async throws {
        let phone = try Device(phone, store), pad = try Device(pad, store)
        try make(on: phone)
        try await phone.mirror.sync()
        try await pad.mirror.sync()
        try phone.write(text, Self.said)
        for _ in 0..<2 { try await phone.mirror.sync(); try await pad.mirror.sync() }
        for device in [phone, pad] {
            #expect(try await device.things() == ["packing"])
            #expect(device.read("things/packing/index.html") == "<p>old")
        }
    }

    /// A clock that is a year ahead says nothing of what is made meanwhile.
    @Test func itsTimeDecidesNothing() async throws {
        let phone = try Device(phone, store), pad = try Device(pad, store)
        try make(on: phone)
        try await phone.mirror.sync()
        try await pad.mirror.sync()
        #expect(try await phone.mirror.deleteThing("packing", at: .now + 365 * 86400))
        try make("<p>new", on: phone)
        for _ in 0..<2 { try await phone.mirror.sync(); try await pad.mirror.sync(at: .now + 366 * 86400) }
        #expect(pad.read("things/packing/index.html") == "<p>new")
        #expect(phone.read("things/packing/index.html") == "<p>new")
    }

    @Test func aLinkInItIsTakenAndNotFollowed() async throws {
        let phone = try Device(phone, store), outside = try Device(pad, store)
        try outside.write("mine", "kept.txt")
        try make(on: phone)
        try FileManager.default.createSymbolicLink(at: phone.folder.appendingPathComponent("things/packing/out"), withDestinationURL: outside.folder)
        #expect(try await phone.mirror.deleteThing("packing"))
        #expect(!phone.has("things/packing"))
        #expect(outside.read("kept.txt") == "mine")
        #expect(try await phone.mirror.deleteThing("../packing") == false)
    }
}
