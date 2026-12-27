import Foundation
import TopoCore
import TopoCoreTesting
import XCTest

@testable import TopoMind

/// The hub's copy of the memory: what its mind writes reaches the records, and what the phone
/// writes reaches the folder.
final class HubMemoryTests: XCTestCase {
    private func folder() -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "hub-memory-\(UUID().uuidString)", directoryHint: .isDirectory)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url.appending(path: "memory", directoryHint: .isDirectory)
    }

    private func write(_ text: String, _ path: String, in folder: URL) throws {
        let url = folder.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    func testAThingMadeOnTheHubReachesThePhoneAndItsTickComesBack() async throws {
        let store = MemoryStore(database: InMemoryRecordDatabase())
        let (mac, phone) = (folder(), folder())
        let hub = HubMemory(folder: mac, store: store, device: DeviceID("hub"))
        let other = HubMemory(folder: phone, store: store, device: DeviceID("phone"))
        try write("<p>", "things/packing/index.html", in: mac)
        let made = try await hub.things()
        XCTAssertEqual(made.map(\.slug), ["packing"])
        let arrived = try await other.things()
        XCTAssertEqual(arrived, made)
        try write("[1]", "things/packing/data.json", in: phone)
        try await other.sync()
        let ticked = try await hub.things()
        XCTAssertEqual(ticked.first?.files["data.json"], "[1]")
        XCTAssertEqual(try String(contentsOf: mac.appending(path: "things/packing/data.json"), encoding: .utf8), "[1]")
    }

    func testManyAskingAtOnceAllSeeWhatWasThereWhenTheyAsked() async throws {
        let store = MemoryStore(database: InMemoryRecordDatabase())
        let mac = folder()
        let hub = HubMemory(folder: mac, store: store, device: DeviceID("hub"))
        try write("<p>", "things/a/index.html", in: mac)
        try await withThrowingTaskGroup(of: [Thing].self) { group in
            for _ in 0..<8 { group.addTask { try await hub.things() } }
            for try await seen in group { XCTAssertEqual(seen.map(\.slug), ["a"]) }
        }
    }

    /// A vault of the person's own linked where the folder goes is read, and nothing of it is synced:
    /// no revision is written, none is brought in, and no baseline is left in it.
    func testALinkedVaultIsReadAndNeverSynced() async throws {
        let store = MemoryStore(database: InMemoryRecordDatabase())
        let (vault, link) = (folder(), folder())
        try write("<p>", "things/a/index.html", in: vault)
        try write("theirs", "note.md", in: vault)
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: String(link.path(percentEncoded: false).dropLast()), withDestinationPath: vault.path(percentEncoded: false))
        let other = HubMemory(folder: folder(), store: store, device: DeviceID("phone"))
        try await other.sync()
        let hub = HubMemory(folder: link, store: store, device: DeviceID("hub"))
        XCTAssertTrue(hub.linked)
        let seen = try await hub.things()
        XCTAssertEqual(seen.map(\.slug), ["a"])
        let records = try await store.read()
        XCTAssertTrue(records.files.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: vault.appending(path: ".topo").path))
        XCTAssertEqual(try String(contentsOf: vault.appending(path: "note.md"), encoding: .utf8), "theirs")
    }

    private func link(_ link: URL, to vault: URL) throws {
        try FileManager.default.createSymbolicLink(atPath: String(link.path(percentEncoded: false).dropLast()),
                                                   withDestinationPath: vault.path(percentEncoded: false))
    }

    /// The real folder swapped for a link while the hub runs, and swapped back: what the link leads
    /// to is read, nothing there is synced, written or deleted, no note is taken for deleted, and
    /// the folder that comes back is synced again.
    func testAFolderSwappedForALinkUnderARunningHubDeletesNothing() async throws {
        let store = MemoryStore(database: InMemoryRecordDatabase())
        let (mac, vault) = (folder(), folder())
        let hub = HubMemory(folder: mac, store: store, device: DeviceID("hub"))
        try write("<p>", "things/a/index.html", in: mac)
        try write("ours", "note.md", in: mac)
        try await hub.sync()
        let before = try await store.read()
        XCTAssertEqual(before.files.count, 2)

        try write("<p>", "things/b/index.html", in: vault)
        try write("theirs", "note.md", in: vault)
        let aside = mac.deletingLastPathComponent().appending(path: "aside", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: mac, to: aside)
        try link(mac, to: vault)
        XCTAssertTrue(hub.linked)
        let seen = try await hub.things()
        XCTAssertEqual(seen.map(\.slug), ["b"])
        try await hub.sync()
        let during = try await store.read()
        XCTAssertEqual(during.files.mapValues(\.text), before.files.mapValues(\.text))
        XCTAssertFalse(FileManager.default.fileExists(atPath: vault.appending(path: ".topo").path))
        XCTAssertEqual(try String(contentsOf: vault.appending(path: "note.md"), encoding: .utf8), "theirs")
        XCTAssertFalse(FileManager.default.fileExists(atPath: vault.appending(path: "things/a").path))

        try FileManager.default.removeItem(atPath: String(mac.path(percentEncoded: false).dropLast()))
        try FileManager.default.moveItem(at: aside, to: mac)
        XCTAssertFalse(hub.linked)
        try write("ours, changed", "note.md", in: mac)
        let back = try await hub.things()
        XCTAssertEqual(back.map(\.slug), ["a"])
        let after = try await store.read()
        XCTAssertEqual(after.files.values.map(\.text).sorted(), ["<p>", "ours, changed"])
    }

    /// The folder taken away under a running hub is filled again, and no note in it is deleted.
    func testAFolderTakenAwayUnderARunningHubIsFilledAgain() async throws {
        let store = MemoryStore(database: InMemoryRecordDatabase())
        let mac = folder()
        let hub = HubMemory(folder: mac, store: store, device: DeviceID("hub"))
        try write("<p>", "things/a/index.html", in: mac)
        try await hub.sync()
        try FileManager.default.removeItem(at: mac)
        let seen = try await hub.things()
        XCTAssertEqual(seen.map(\.slug), ["a"])
        XCTAssertEqual(try String(contentsOf: mac.appending(path: "things/a/index.html"), encoding: .utf8), "<p>")
    }

    private static let path = ["com~apple~CloudDocs", "Obsidian", "Topo"]

    /// The phone's vault in iCloud Drive is read and written where it is, once it has reached this
    /// Mac: nothing is synced from here, and what is another mirror's in it is not touched.
    func testThePhonesVaultInICloudDriveIsUsedWhereItIs() async throws {
        let store = MemoryStore(database: InMemoryRecordDatabase())
        let (mac, drive) = (folder(), folder())
        let hub = HubMemory(folder: mac, store: store, device: DeviceID("hub"), drive: drive)
        let vault = Self.path.reduce(drive) { $0.appending(path: $1, directoryHint: .isDirectory) }
        try write("<p>", "things/a/index.html", in: vault)
        try write("{}", ".topo/mirror.json", in: vault)
        try await store.setPlace(XCTUnwrap(VaultPlace.iCloudDrive(at: Self.path)))
        let seen = try await hub.things()
        XCTAssertEqual(seen.map(\.slug), ["a"])
        XCTAssertTrue(hub.linked)
        try write("[1]", "things/a/data.json", in: mac)
        XCTAssertEqual(try String(contentsOf: vault.appending(path: "things/a/data.json"), encoding: .utf8), "[1]")
        try await hub.sync()
        let records = try await store.read()
        XCTAssertTrue(records.files.isEmpty)
        XCTAssertEqual(try String(contentsOf: vault.appending(path: ".topo/mirror.json"), encoding: .utf8), "{}")
    }

    /// The link follows the phone's folder, goes when the memory comes back to the phone, and takes
    /// no file of either vault with it.
    func testTheLinkFollowsThePhonesFolder() async throws {
        let store = MemoryStore(database: InMemoryRecordDatabase())
        let (mac, drive) = (folder(), folder())
        let hub = HubMemory(folder: mac, store: store, device: DeviceID("hub"), drive: drive)
        let other = ["iCloud~md~obsidian", "Documents", "Notes"]
        for (path, slug) in [(Self.path, "a"), (other, "b")] {
            try write("<p>", "things/\(slug)/index.html", in: path.reduce(drive) { $0.appending(path: $1, directoryHint: .isDirectory) })
            try await store.setPlace(XCTUnwrap(VaultPlace.iCloudDrive(at: path)))
            let seen = try await hub.things()
            XCTAssertEqual(seen.map(\.slug), [slug])
        }
        try await store.setPlace(.phone)
        try await hub.sync()
        XCTAssertFalse(hub.linked)
        for (path, slug) in [(Self.path, "a"), (other, "b")] {
            let page = (path + ["things", slug, "index.html"]).joined(separator: "/")
            XCTAssertTrue(FileManager.default.fileExists(atPath: drive.appending(path: page).path(percentEncoded: false)))
        }
    }

    /// A link of the person's own, and a real folder, are left as they are whatever the phone says.
    func testALinkOfThePersonsOwnAndARealFolderStand() async throws {
        let store = MemoryStore(database: InMemoryRecordDatabase())
        let (own, real, drive, theirs) = (folder(), folder(), folder(), folder())
        try write("<p>", "things/drive/index.html", in: Self.path.reduce(drive) { $0.appending(path: $1, directoryHint: .isDirectory) })
        try await store.setPlace(XCTUnwrap(VaultPlace.iCloudDrive(at: Self.path)))
        try write("<p>", "things/theirs/index.html", in: theirs)
        try FileManager.default.createDirectory(at: own.deletingLastPathComponent(), withIntermediateDirectories: true)
        try link(own, to: theirs)
        let linked = try await HubMemory(folder: own, store: store, device: DeviceID("hub"), drive: drive).things()
        XCTAssertEqual(linked.map(\.slug), ["theirs"])
        try write("<p>", "things/real/index.html", in: real)
        let hub = HubMemory(folder: real, store: store, device: DeviceID("hub"), drive: drive)
        let kept = try await hub.things()
        XCTAssertEqual(kept.map(\.slug), ["real"])
        XCTAssertFalse(hub.linked)
    }

    /// A development hub and a released one share the mind's directory and never a folder in it.
    func testEachRecordEnvironmentHasAFolderOfItsOwn() {
        XCTAssertNotEqual(HubMemory.folder(production: true), HubMemory.folder(production: false))
    }
}
