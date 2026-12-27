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

    /// A development hub and a released one share the mind's directory and never a folder in it.
    func testEachRecordEnvironmentHasAFolderOfItsOwn() {
        XCTAssertNotEqual(HubMemory.folder(production: true), HubMemory.folder(production: false))
    }
}
