import Foundation
import TopoCore
import TopoCoreTesting
import XCTest

@testable import TopoMind

/// The hub's memory is the vault's one folder in iCloud Drive: found by what the phone says of it,
/// worked in where it is, and never copied or synced from here.
final class HubMemoryTests: XCTestCase {
    private let store = MemoryStore(database: InMemoryRecordDatabase())
    private static let path = ["com~apple~CloudDocs", "Obsidian", "Topo"]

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

    private func text(_ path: String, in folder: URL) throws -> String {
        try String(contentsOf: folder.appending(path: path), encoding: .utf8)
    }

    private func plain(_ url: URL) -> String { String(url.path(percentEncoded: false).dropLast()) }

    private func isLink(_ url: URL) -> Bool { (try? FileManager.default.destinationOfSymbolicLink(atPath: plain(url))) != nil }

    private func vault(_ path: [String] = path, in drive: URL) -> URL {
        path.reduce(drive) { $0.appending(path: $1, directoryHint: .isDirectory) }
    }

    private func missing(_ hub: HubMemory, _ expected: HubMemory.Missing, line: UInt = #line) async {
        do { _ = try await hub.things(); XCTFail("found a memory", line: line) } catch {
            XCTAssertEqual(error as? HubMemory.Missing, expected, line: line)
        }
    }

    func testThePhonesVaultIsWorkedInWhereItIs() async throws {
        let (mac, drive) = (folder(), folder())
        let hub = HubMemory(folder: mac, store: store, device: DeviceID("hub"), drive: drive)
        let vault = vault(in: drive)
        try write("<p>", "things/a/index.html", in: vault)
        try write("{}", ".topo/mirror.json", in: vault)
        try await store.setPlace(XCTUnwrap(VaultPlace.iCloudDrive(at: Self.path)))
        let seen = try await hub.things()
        XCTAssertEqual(seen.map(\.slug), ["a"])
        XCTAssertTrue(isLink(mac))
        try write("[1]", "things/a/data.json", in: mac)
        XCTAssertEqual(try text("things/a/data.json", in: vault), "[1]")
        try write("[2]", "things/a/data.json", in: vault)
        let ticked = try await hub.things()
        XCTAssertEqual(ticked.first?.files["data.json"], "[2]")
        let records = try await store.read()
        XCTAssertTrue(records.files.isEmpty)
        XCTAssertEqual(try text(".topo/mirror.json", in: vault), "{}")
    }

    /// The link follows the phone's folder, goes when the memory is back on the phone or its folder is
    /// not here, and takes no file with it.
    func testTheLinkFollowsThePhonesFolder() async throws {
        let (mac, drive) = (folder(), folder())
        let hub = HubMemory(folder: mac, store: store, device: DeviceID("hub"), drive: drive)
        await missing(hub, .unsaid)
        // The name is held, so the mind makes no folder there that would stand in the link's way.
        XCTAssertThrowsError(try FileManager.default.createDirectory(at: mac.appending(path: "things"), withIntermediateDirectories: true))
        XCTAssertTrue(try String(contentsOfFile: plain(mac), encoding: .utf8).contains("has not said where"))
        XCTAssertEqual(HubMemory.folders(at: mac), [])
        let other = ["iCloud~md~obsidian", "Documents", "Notes"], absent = ["iCloud~md~obsidian", "Documents", "Later"]
        for (path, slug) in [(Self.path, "a"), (other, "b")] {
            try write("<p>", "things/\(slug)/index.html", in: vault(path, in: drive))
            try await store.setPlace(XCTUnwrap(VaultPlace.iCloudDrive(at: path)))
            let seen = try await hub.things()
            XCTAssertEqual(seen.map(\.slug), [slug])
            XCTAssertEqual(HubMemory.folders(at: mac), [plain(vault(path, in: drive))])
        }
        try await store.setPlace(XCTUnwrap(VaultPlace.iCloudDrive(at: absent)))
        await missing(hub, .notArrived(plain(vault(absent, in: drive))))
        XCTAssertFalse(isLink(mac))
        try await store.setPlace(XCTUnwrap(VaultPlace.iCloudDrive(at: other)))
        try await hub.vault()
        try await store.setPlace(.phone)
        await missing(hub, .onThePhone)
        XCTAssertFalse(isLink(mac))
        XCTAssertEqual(try text("things/a/index.html", in: vault(in: drive)), "<p>")
        XCTAssertEqual(try text("things/b/index.html", in: vault(other, in: drive)), "<p>")
    }

    /// A real folder at the link's name is named and left whole.
    func testARealFolderInTheWayIsLeftAndNamed() async throws {
        let (mac, drive) = (folder(), folder())
        try write("mine", "note.md", in: mac)
        try write("<p>", "things/a/index.html", in: vault(in: drive))
        try await store.setPlace(XCTUnwrap(VaultPlace.iCloudDrive(at: Self.path)))
        await missing(HubMemory(folder: mac, store: store, device: DeviceID("hub"), drive: drive), .inTheWay(plain(mac)))
        XCTAssertEqual(try text("note.md", in: mac), "mine")
    }

    /// A link of the person's own, leading outside iCloud Drive, stands whatever the phone says.
    func testALinkOfThePersonsOwnStands() async throws {
        let (mac, theirs) = (folder(), folder())
        try write("<p>", "things/theirs/index.html", in: theirs)
        try FileManager.default.createDirectory(at: mac.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: plain(mac), withDestinationPath: plain(theirs))
        let seen = try await HubMemory(folder: mac, store: store, device: DeviceID("hub"), drive: folder()).things()
        XCTAssertEqual(seen.map(\.slug), ["theirs"])
    }

    /// A folder this Mac may not read is said to be that, and never read as holding nothing: the
    /// vault, the Things in it, or the folder above, which leaves the link where it was.
    func testAFolderThatCannotBeReadIsNotAnEmptyOne() async throws {
        let (mac, drive) = (folder(), folder())
        let hub = HubMemory(folder: mac, store: store, device: DeviceID("hub"), drive: drive)
        let vault = vault(in: drive)
        try write("<p>", "things/a/index.html", in: vault)
        try await store.setPlace(XCTUnwrap(VaultPlace.iCloudDrive(at: Self.path)))
        try await hub.vault()
        for shut in [vault, vault.appending(path: "things"), vault.deletingLastPathComponent()] {
            let path = shut.path(percentEncoded: false)
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path) }
            do { _ = try await hub.things(); XCTFail("read \(path)") } catch HubMemory.Missing.unreadable {}
            XCTAssertTrue(isLink(mac), path)
        }
        let seen = try await hub.things()
        XCTAssertEqual(seen.map(\.slug), ["a"])
    }

    /// A vault's folder that is a link leads out of the vaults' own folders, and is not followed.
    func testAVaultThatIsALinkIsNotFollowed() async throws {
        let (mac, drive, outside) = (folder(), folder(), folder())
        try write("secret", "note.md", in: outside)
        let vault = vault(in: drive)
        try FileManager.default.createDirectory(at: vault.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: plain(vault), withDestinationPath: plain(outside))
        try await store.setPlace(XCTUnwrap(VaultPlace.iCloudDrive(at: Self.path)))
        do { try await HubMemory(folder: mac, store: store, device: DeviceID("hub"), drive: drive).vault(); XCTFail("followed") } catch HubMemory.Missing.unreadable {}
        XCTAssertFalse(isLink(mac))
    }

    /// What the mind writes in the old folder after the vault has moved is named until it is put
    /// right, however often the phone's old word was read again meanwhile and whatever launch asks.
    /// What the move carried is not.
    func testWhatWasWrittenAsTheVaultMovedIsNamed() async throws {
        let (mac, drive) = (folder(), folder())
        let hub = HubMemory(folder: mac, store: store, device: DeviceID("hub"), drive: drive)
        let other = ["iCloud~md~obsidian", "Documents", "Notes"], old = vault(in: drive), new = vault(other, in: drive)
        try write("before", "before.md", in: old)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: old.appending(path: "before.md").path(percentEncoded: false))
        try await store.setPlace(XCTUnwrap(VaultPlace.iCloudDrive(at: Self.path)))
        try await hub.vault()
        try write("carried", "carried.md", in: mac)
        try write("carried", "carried.md", in: new)
        try write("mine", "notes/during.md", in: mac)
        // The phone could not say it had moved: the old word stands, and is read again.
        try await hub.vault()
        try await store.setPlace(XCTUnwrap(VaultPlace.iCloudDrive(at: other)))
        try await hub.vault()
        for asked in [hub, HubMemory(folder: mac, store: store, device: DeviceID("hub"), drive: drive)] {
            try await asked.vault()
            let said = await asked.leftBehind()
            let left = try XCTUnwrap(said)
            XCTAssertTrue(left.contains("notes/during.md"), left)
            XCTAssertFalse(left.contains("before.md") || left.contains("carried.md"), left)
        }
        XCTAssertEqual(try text("notes/during.md", in: old), "mine")
        try write("mine", "notes/during.md", in: new)
        let after = await hub.leftBehind()
        XCTAssertNil(after)
    }

    /// An answer read before the vault moved and landing after a newer one does not lead the link back.
    func testALateAnswerDoesNotLeadTheLinkBack() async throws {
        let late = LateFetch(base: InMemoryRecordDatabase()), store = MemoryStore(database: late)
        let (mac, drive) = (folder(), folder())
        let hub = HubMemory(folder: mac, store: store, device: DeviceID("hub"), drive: drive)
        let other = ["iCloud~md~obsidian", "Documents", "Notes"]
        for path in [Self.path, other] { try write("x", "note.md", in: vault(path, in: drive)) }
        try await store.setPlace(XCTUnwrap(VaultPlace.iCloudDrive(at: Self.path)))
        late.holdNext()
        let first = Task { try await hub.vault() }
        while !late.holding { await Task.yield() }
        try await store.setPlace(XCTUnwrap(VaultPlace.iCloudDrive(at: other)))
        try await hub.vault()
        late.release()
        let found = try await first.value
        XCTAssertEqual(plain(found), plain(vault(other, in: drive)))
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: plain(mac)), plain(vault(other, in: drive)))
    }

    func testManyAskingAtOnceAllFindIt() async throws {
        let (mac, drive) = (folder(), folder())
        let hub = HubMemory(folder: mac, store: store, device: DeviceID("hub"), drive: drive)
        try write("<p>", "things/a/index.html", in: vault(in: drive))
        try await store.setPlace(XCTUnwrap(VaultPlace.iCloudDrive(at: Self.path)))
        try await withThrowingTaskGroup(of: [Thing].self) { group in
            for _ in 0..<8 { group.addTask { try await hub.things() } }
            for try await seen in group { XCTAssertEqual(seen.map(\.slug), ["a"]) }
        }
    }

    /// A development hub and a released one share a working directory and not their records.
    func testEachRecordEnvironmentHasALinkOfItsOwn() {
        XCTAssertNotEqual(HubMemory.folder(production: true), HubMemory.folder(production: false))
    }
}

/// A database whose next fetch reads the store at once and answers only when let go.
private final class LateFetch: ForwardingDatabase, @unchecked Sendable {
    let base: any RecordDatabase
    private let lock = NSLock()
    private var hold = false, waiter: CheckedContinuation<Void, Never>?

    init(base: any RecordDatabase) { self.base = base }

    var holding: Bool { lock.withLock { waiter != nil } }
    func holdNext() { lock.withLock { hold = true } }
    func release() { lock.withLock { defer { waiter = nil }; return waiter }?.resume() }

    func fetch(_ ids: [RecordID], through base: any RecordDatabase) async throws -> [RecordID: Record] {
        let found = try await base.fetch(ids)
        if lock.withLock({ defer { hold = false }; return hold }) {
            await withCheckedContinuation { next in lock.withLock { waiter = next } }
        }
        return found
    }
}
