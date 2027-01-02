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

    /// What is made under the name later, before or after any pass, is lost by nobody, reaches no other
    /// device, and is told of.
    @Test(arguments: [true, false]) func oneMadeUnderTheNameLaterStaysWhereItWasMade(afterAPass: Bool) async throws {
        let phone = try Device(phone, store), pad = try Device(pad, store)
        try make(on: phone)
        try await phone.mirror.sync()
        try await pad.mirror.sync()
        #expect(try await phone.mirror.deleteThing("packing"))
        if afterAPass { for _ in 0..<2 { try await phone.mirror.sync(); try await pad.mirror.sync() } }
        try make(on: phone)
        try phone.write(Self.picture, "things/packing/one.jpg")
        for _ in 0..<3 { phone.again(); try await phone.mirror.sync(); try await pad.mirror.sync() }
        #expect(phone.read("things/packing/thing.json") == Self.about)
        #expect(phone.read("things/packing/index.html") == "<p>old")
        #expect(phone.has("things/packing/one.jpg"))
        let read = try await phone.mirror.texts(under: VaultPath("things")!)
        #expect(Thing.read(read.files).first?.trouble?.contains("another name") == true)
        #expect(!pad.has("things/packing"))
        #expect(try await live() == [Self.said])
        // Under another name it goes everywhere.
        try FileManager.default.moveItem(at: phone.folder.appendingPathComponent("things/packing"), to: phone.folder.appendingPathComponent("things/packing-2"))
        for _ in 0..<2 { try await phone.mirror.sync(); try await pad.mirror.sync() }
        #expect(try await pad.things() == ["packing-2"])
        #expect(pad.read("things/packing-2/index.html") == "<p>old")
    }

    /// The word of it is here and has not arrived: the Thing is not shown as if nothing were said.
    @Test func wordThatHasNotArrivedIsNotPassedOver() throws {
        let page = VaultPath("things/packing/index.html")!, other = VaultPath("things/tides/index.html")!
        let read = Thing.read([page: "<p>", other: "<p>"], unreadable: [ThingDeletion.path(of: "packing")!])
        #expect(read.first { $0.slug == "packing" }?.trouble?.contains("not on this device yet") == true)
        #expect(read.first { $0.slug == "tides" }?.trouble == nil)
    }

    /// The pad's own by that name, never synced, leaves the shelf and is never taken away.
    @Test func oneNeverSyncedIsKeptForGood() async throws {
        let phone = try Device(phone, store), pad = try Device(pad, store)
        try make("<p>mine", on: pad)
        try pad.write(Self.picture, "things/packing/one.jpg")
        try make(on: phone)
        try await phone.mirror.sync()
        #expect(try await phone.mirror.deleteThing("packing"))
        for _ in 0..<2 { try await phone.mirror.sync(); try await pad.mirror.sync() }
        #expect(try await pad.things() == [])
        let name = try #require(try hidden(".topo-kept-packing-", on: pad).first)
        #expect(pad.read("things/\(name)/index.html") == "<p>mine")
        #expect(pad.has("things/\(name)/one.jpg"))
        #expect(try await live() == [Self.said])
    }

    private func hidden(_ prefix: String, on device: Device) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: device.folder.appendingPathComponent("things").path).filter { $0.hasPrefix(prefix) }
    }

    /// Words of the pad's that no other device has are never taken away.
    @Test func anUnsentEditIsKeptForGood() async throws {
        let phone = try Device(phone, store), pad = try Device(pad, store)
        try make(on: phone)
        try await phone.mirror.sync()
        try await pad.mirror.sync()
        try pad.write("<p>offline", "things/packing/index.html")
        #expect(try await phone.mirror.deleteThing("packing"))
        try await phone.mirror.sync()
        try await pad.mirror.sync()
        let name = try #require(try hidden(".topo-kept-packing-", on: pad).first)
        #expect(pad.read("things/\(name)/index.html") == "<p>offline")
        #expect(!pad.has("things/packing"))
        #expect(try await live() == [Self.said])
    }

    /// The pad's pass sent the Thing and was cut off before it saved that it had.
    @Test func aPassCutOffBeforeItsBaselineLeavesNoneOnTheShelf() async throws {
        let phone = try Device(phone, store), pad = try Device(pad, store)
        try pad.write("note", "note.md")
        try await pad.mirror.sync()
        let baseline = pad.folder.appendingPathComponent(".topo/mirror.json"), before = try Data(contentsOf: baseline)
        try make(on: pad)
        try await pad.mirror.sync()
        try before.write(to: baseline)
        pad.again()
        try await phone.mirror.sync()
        #expect(try await phone.mirror.deleteThing("packing"))
        try await phone.mirror.sync()
        for _ in 0..<2 { try await pad.mirror.sync() }
        #expect(!pad.has("things/packing"))
        #expect(try await pad.things() == [])
        #expect(pad.has("note.md"))
    }

    /// Other words had synced at the marker's path before the Thing was deleted.
    @Test func otherWordsThereBeforeDoNotHideADeletion() async throws {
        let phone = try Device(phone, store), pad = try Device(pad, store)
        try make(on: phone)
        try phone.write("words", Self.said)
        try await phone.mirror.sync()
        try await pad.mirror.sync()
        #expect(pad.read(Self.said) == "words")
        #expect(try await phone.mirror.deleteThing("packing"))
        try await phone.mirror.sync()
        try await pad.mirror.sync()
        #expect(!pad.has("things/packing"))
        #expect(pad.read(Self.said) == ThingDeletion.text)
    }

    @Test func twoDeletionsMadeApartAreOne() async throws {
        let phone = try Device(phone, store), pad = try Device(pad, store)
        try make(on: phone)
        try await phone.mirror.sync()
        try await pad.mirror.sync()
        #expect(try await phone.mirror.deleteThing("packing"))
        #expect(try await pad.mirror.deleteThing("packing"))
        for _ in 0..<2 { try await phone.mirror.sync(); try await pad.mirror.sync() }
        #expect(!phone.has("things/packing") && !pad.has("things/packing"))
        #expect(try await live() == [Self.said])
    }

    /// iCloud brings the word of a deletion before it takes the files away.
    @Test func theWordBeforeTheRemovalsSendsNothingBack() async throws {
        let phone = try Device(phone, store)
        try make(on: phone)
        try await phone.mirror.sync()
        try phone.write(ThingDeletion.text, Self.said)
        for _ in 0..<2 { try await phone.mirror.sync() }
        #expect(try await live() == [Self.said])
        try FileManager.default.removeItem(at: phone.folder.appendingPathComponent("things/packing"))
        for _ in 0..<2 { try await phone.mirror.sync() }
        #expect(try await live() == [Self.said])
        #expect(try await phone.things() == [])
    }

    /// Taken away in Files, or written over, on a device that has synced it: it is put back, and nothing of
    /// the new one is lost.
    @Test(arguments: [nil, "", "words"]) func theWordIsPutBack(instead: String?) async throws {
        let phone = try Device(phone, store), pad = try Device(pad, store)
        try make(on: phone)
        try await phone.mirror.sync()
        try await pad.mirror.sync()
        #expect(try await phone.mirror.deleteThing("packing"))
        for _ in 0..<2 { try await phone.mirror.sync(); try await pad.mirror.sync() }
        try FileManager.default.removeItem(at: phone.folder.appendingPathComponent(Self.said))
        if let instead { try phone.write(instead, Self.said) }
        try make("<p>new", on: phone)
        for _ in 0..<2 { try await phone.mirror.sync(); try await pad.mirror.sync() }
        #expect(phone.read(Self.said) == ThingDeletion.text && pad.read(Self.said) == ThingDeletion.text)
        #expect(phone.read("things/packing/index.html") == "<p>new")
        #expect(try await live() == [Self.said])
    }

    /// Another device's deletion hides the folder here with its pictures, and it stays. Where it was
    /// deleted nothing is left.
    @Test func whatAnotherDevicesDeletionTakesIsKept() async throws {
        let phone = try Device(phone, store), pad = try Device(pad, store)
        try make(on: phone)
        try await phone.mirror.sync()
        try await pad.mirror.sync()
        try pad.write(Self.picture, "things/packing/one.jpg")
        #expect(try await phone.mirror.deleteThing("packing"))
        try await phone.mirror.sync()
        for _ in 0..<3 { pad.again(); try await pad.mirror.sync() }
        let kept = try hidden(".topo-kept-packing-", on: pad), name = try #require(kept.first)
        #expect(kept.count == 1)
        #expect(pad.has("things/\(name)/one.jpg"))
        #expect(try await pad.things() == [])
        #expect(try await live() == [Self.said])
        #expect(try FileManager.default.contentsOfDirectory(atPath: phone.folder.appendingPathComponent("things").path) == ["packing.deleted.json"])
    }

    /// As a device that had not read of the deletion when it wrote, or one on an older build, sends it.
    @Test func anEditSentAfterTheDeletionIsEndedAndNeverPutHere() async throws {
        let phone = try Device(phone, store), page = VaultPath("things/packing/index.html")!
        try make(on: phone)
        try await phone.mirror.sync()
        let before = try await store.read(), late = try await store.writer(for: pad)
        #expect(try await phone.mirror.deleteThing("packing"))
        try await phone.mirror.sync()
        try await late.write("<p>late", to: page, after: before.heads(of: page), continuing: try await store.read())
        for _ in 0..<2 {
            try await phone.mirror.sync()
            #expect(!phone.has("things/packing"))
        }
        #expect(try await live() == [Self.said])
    }

    /// What an agent that was still at work writes is no Thing, and goes nowhere.
    @Test func whatIsWrittenAfterwardsIsNoThing() async throws {
        let phone = try Device(phone, store)
        try make(on: phone)
        try await phone.mirror.sync()
        #expect(try await phone.mirror.deleteThing("packing"))
        try phone.write("3", "things/packing/data.json")
        for _ in 0..<2 { try await phone.mirror.sync() }
        #expect(try await phone.things() == [])
        #expect(try await live() == [Self.said])
    }

    @Test(arguments: ["", "{", "{}", #"{"deleted":false}"#, #"{"deleted":tru"#, #"["deleted"]"#])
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
