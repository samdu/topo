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
        let linked = await hub.linked
        XCTAssertTrue(linked)
        let seen = try await hub.things()
        XCTAssertEqual(seen.map(\.slug), ["a"])
        let records = try await store.read()
        XCTAssertTrue(records.files.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: vault.appending(path: ".topo").path))
        XCTAssertEqual(try String(contentsOf: vault.appending(path: "note.md"), encoding: .utf8), "theirs")
    }

    /// A development hub and a released one share the mind's directory and never a folder in it.
    func testEachRecordEnvironmentHasAFolderOfItsOwn() {
        XCTAssertNotEqual(HubMemory.folder(production: true), HubMemory.folder(production: false))
    }
}
