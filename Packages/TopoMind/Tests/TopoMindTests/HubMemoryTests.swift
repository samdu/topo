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

    /// The mind's config directory, beside its working one.
    private func config(_ mac: URL) -> URL { mac.deletingLastPathComponent().appending(path: "claude", directoryHint: .isDirectory) }

    /// The folders outside its own the mind's settings let it into.
    private func allowed(_ mac: URL) throws -> [String] {
        guard let data = try? Data(contentsOf: config(mac).appending(path: "settings.json")) else { return [] }
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return (object["permissions"] as? [String: Any])?["additionalDirectories"] as? [String] ?? []
    }

    private func missing(_ hub: HubMemory, _ expected: HubMemory.Missing, line: UInt = #line) async {
        do { _ = try await hub.things(); XCTFail("found a memory", line: line) } catch {
            XCTAssertEqual(error as? HubMemory.Missing, expected, line: line)
        }
    }

    /// iCloud Drive's part is stood in for: a file nobody may read, until it is asked for.
    func testAFileTakenOffThisMacIsBroughtBeforeTheThingsAreRead() async throws {
        let (mac, drive) = (folder(), folder())
        let vault = vault(in: drive)
        try write("<p>", "things/a/index.html", in: vault)
        let page = vault.appending(path: "things/a/index.html").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: page)
        try await store.setPlace(XCTUnwrap(VaultPlace.iCloudDrive(at: Self.path)), by: DeviceID("phone"))
        let away = try await HubMemory(folder: mac, config: config(mac), store: store, device: DeviceID("hub"), drive: drive).things()
        XCTAssertEqual(away.first?.trouble, "some of its files are not on this device yet")
        let hub = HubMemory(folder: mac, config: config(mac), store: store, device: DeviceID("hub"), drive: drive, warm: { folder in
            XCTAssertEqual(folder.lastPathComponent, "things")
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: page)
            return .init()
        })
        let seen = try await hub.things()
        XCTAssertEqual(seen.first?.files["index.html"], "<p>")
        XCTAssertNil(seen.first?.trouble)
    }

    /// What the mind's processes inherit, and what the listing's own thread is left with.
    func testAProcessThatBringsWhatIsOpenedStillDoesAfterAListing() async throws {
        let type = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, before = getiopolicy_np(type, IOPOL_SCOPE_PROCESS)
        defer { setiopolicy_np(type, IOPOL_SCOPE_PROCESS, before) }
        setiopolicy_np(type, IOPOL_SCOPE_PROCESS, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        HubMemory.bringsWhatIsOpened()
        XCTAssertEqual(getiopolicy_np(type, IOPOL_SCOPE_PROCESS), IOPOL_MATERIALIZE_DATALESS_FILES_ON)
        let (mac, drive) = (folder(), folder())
        try write("<p>", "things/a/index.html", in: vault(in: drive))
        try await store.setPlace(XCTUnwrap(VaultPlace.iCloudDrive(at: Self.path)), by: DeviceID("phone"))
        let seen = try await HubMemory(folder: mac, config: config(mac), store: store, device: DeviceID("hub"), drive: drive).things()
        XCTAssertEqual(seen.map(\.slug), ["a"])
        XCTAssertEqual(getiopolicy_np(type, IOPOL_SCOPE_PROCESS), IOPOL_MATERIALIZE_DATALESS_FILES_ON)
    }

    func testThePhonesVaultIsWorkedInWhereItIs() async throws {
        let (mac, drive) = (folder(), folder())
        let hub = HubMemory(folder: mac, config: config(mac), store: store, device: DeviceID("hub"), drive: drive)
        let vault = vault(in: drive)
        try write("<p>", "things/a/index.html", in: vault)
        try write("{}", ".topo/mirror.json", in: vault)
        try await store.setPlace(XCTUnwrap(VaultPlace.iCloudDrive(at: Self.path)), by: DeviceID("phone"), chosen: true)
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

    /// The mind pins and archives in the phone's own folder, one leaving the other be, and a page's own
    /// `shelf.json` is left alone. Mutant: it is written over.
    func testAThingIsPinnedAndPutAway() async throws {
        let (mac, drive) = (folder(), folder())
        let hub = HubMemory(folder: mac, config: config(mac), store: store, device: DeviceID("hub"), drive: drive)
        let vault = vault(in: drive)
        for name in ["things/a/index.html", "things/a/.agents/one.jsonl", "things/b/index.html"] { try write("<p>", name, in: vault) }
        try await store.setPlace(XCTUnwrap(VaultPlace.iCloudDrive(at: Self.path)), by: DeviceID("phone"), chosen: true)
        try await hub.place("b", pinned: true)
        try await hub.place("b", archived: true)
        try await hub.place("b", archived: false)
        let seen = try await hub.things()
        XCTAssertEqual(seen.map(\.slug), ["b", "a"])
        XCTAssertEqual(seen.map(\.pinned), [true, false])
        XCTAssertEqual(seen.map(\.archived), [false, false])
        XCTAssertEqual(try text("things/b/shelf.json", in: vault), Thing.placed(pinned: true, archived: false))
        try write(#"{"rows":3}"#, "things/a/shelf.json", in: vault)
        do { try await hub.place("a", pinned: true); XCTFail("pinned over the page's own file") } catch { XCTAssertEqual(error as? HubMemory.Missing, .unwritten("a", why: "its page has a shelf.json of its own")) }
        XCTAssertEqual(try text("things/a/shelf.json", in: vault), #"{"rows":3}"#)
        for slug in ["c", "../b", ""] {
            do { try await hub.place(slug, pinned: true); XCTFail("pinned \(slug)") } catch { XCTAssertEqual(error as? HubMemory.Missing, .noThing(slug)) }
        }
    }

    /// It is said beside the folder, which is what the phone acts on, and the hub syncs nothing itself.
    func testADeletedThingIsSaidToBe() async throws {
        let (mac, drive) = (folder(), folder())
        let hub = HubMemory(folder: mac, config: config(mac), store: store, device: DeviceID("hub"), drive: drive)
        let vault = vault(in: drive)
        for name in ["things/a/index.html", "things/a/.agents/one.jsonl", "things/b/index.html"] { try write("<p>", name, in: vault) }
        try await store.setPlace(XCTUnwrap(VaultPlace.iCloudDrive(at: Self.path)), by: DeviceID("phone"), chosen: true)
        try await hub.delete("a")
        // Brought back with no page, it is not shown, and the second takes it.
        try write("[1]", "things/a/data.json", in: vault)
        try await hub.delete("a")
        XCTAssertFalse(FileManager.default.fileExists(atPath: vault.appending(path: "things/a").path))
        let said = try text("things/a.deleted.json", in: vault)
        XCTAssertEqual(ThingDeletion.read([try XCTUnwrap(ThingDeletion.path(of: "a")): said]), ["a"])
        let left = try await hub.things()
        XCTAssertEqual(left.map(\.slug), ["b"])
        for slug in ["c", "../b", ""] {
            do { try await hub.delete(slug); XCTFail("deleted \(slug)") } catch { XCTAssertEqual(error as? HubMemory.Missing, .noThing(slug)) }
        }
    }

    /// The link follows the phone's folder, goes when the memory is back on the phone or its folder is
    /// not here, and takes no file with it.
    func testTheLinkFollowsThePhonesFolder() async throws {
        let (mac, drive) = (folder(), folder())
        let hub = HubMemory(folder: mac, config: config(mac), store: store, device: DeviceID("hub"), drive: drive)
        await missing(hub, .unsaid)
        // The name is held, so the mind makes no folder there that would stand in the link's way.
        XCTAssertThrowsError(try FileManager.default.createDirectory(at: mac.appending(path: "things"), withIntermediateDirectories: true))
        XCTAssertTrue(try String(contentsOfFile: plain(mac), encoding: .utf8).contains("has not said where"))
        XCTAssertEqual(try allowed(mac), [])
        let other = ["iCloud~md~obsidian", "Documents", "Notes"], absent = ["iCloud~md~obsidian", "Documents", "Later"]
        for (path, slug) in [(Self.path, "a"), (other, "b")] {
            try write("<p>", "things/\(slug)/index.html", in: vault(path, in: drive))
            try await store.setPlace(XCTUnwrap(VaultPlace.iCloudDrive(at: path)), by: DeviceID("phone"), chosen: true)
            let seen = try await hub.things()
            XCTAssertEqual(seen.map(\.slug), [slug])
            // The one it left is let go of.
            XCTAssertEqual(try allowed(mac), [plain(vault(path, in: drive))])
        }
        try await store.setPlace(XCTUnwrap(VaultPlace.iCloudDrive(at: absent)), by: DeviceID("phone"), chosen: true)
        await missing(hub, .notArrived(plain(vault(absent, in: drive))))
        XCTAssertFalse(isLink(mac))
        try await store.setPlace(XCTUnwrap(VaultPlace.iCloudDrive(at: other)), by: DeviceID("phone"), chosen: true)
        try await hub.vault()
        try await store.setPlace(.phone, by: DeviceID("phone"), chosen: true)
        await missing(hub, .onThePhone)
        XCTAssertFalse(isLink(mac))
        XCTAssertEqual(try allowed(mac), [])
        XCTAssertEqual(try text("things/a/index.html", in: vault(in: drive)), "<p>")
        XCTAssertEqual(try text("things/b/index.html", in: vault(other, in: drive)), "<p>")
    }

    /// A real folder at the link's name is named and left whole.
    func testARealFolderInTheWayIsLeftAndNamed() async throws {
        let (mac, drive) = (folder(), folder())
        try write("mine", "note.md", in: mac)
        try write("<p>", "things/a/index.html", in: vault(in: drive))
        try await store.setPlace(XCTUnwrap(VaultPlace.iCloudDrive(at: Self.path)), by: DeviceID("phone"), chosen: true)
        await missing(HubMemory(folder: mac, config: config(mac), store: store, device: DeviceID("hub"), drive: drive), .inTheWay(plain(mac)))
        XCTAssertEqual(try text("note.md", in: mac), "mine")
    }

    /// A link of the person's own, leading outside iCloud Drive, stands whatever the phone says.
    func testALinkOfThePersonsOwnStands() async throws {
        let (mac, theirs) = (folder(), folder())
        try write("<p>", "things/theirs/index.html", in: theirs)
        try FileManager.default.createDirectory(at: mac.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: plain(mac), withDestinationPath: plain(theirs))
        let seen = try await HubMemory(folder: mac, config: config(mac), store: store, device: DeviceID("hub"), drive: folder()).things()
        XCTAssertEqual(seen.map(\.slug), ["theirs"])
    }

    /// A folder this Mac may not read is said to be that, and never read as holding nothing: the
    /// vault, the Things in it, or the folder above, which leaves the link where it was.
    func testAFolderThatCannotBeReadIsNotAnEmptyOne() async throws {
        let (mac, drive) = (folder(), folder())
        let hub = HubMemory(folder: mac, config: config(mac), store: store, device: DeviceID("hub"), drive: drive)
        let vault = vault(in: drive)
        try write("<p>", "things/a/index.html", in: vault)
        try await store.setPlace(XCTUnwrap(VaultPlace.iCloudDrive(at: Self.path)), by: DeviceID("phone"), chosen: true)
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
        try await store.setPlace(XCTUnwrap(VaultPlace.iCloudDrive(at: Self.path)), by: DeviceID("phone"), chosen: true)
        do { try await HubMemory(folder: mac, config: config(mac), store: store, device: DeviceID("hub"), drive: drive).vault(); XCTFail("followed") } catch HubMemory.Missing.unreadable {}
        XCTAssertFalse(isLink(mac))
    }

    /// An answer read before the vault moved, landing after a newer ask began, does not lead the link
    /// back: the newer ask reads only once the older has been followed.
    func testALateAnswerDoesNotLeadTheLinkBack() async throws {
        let late = LateFetch(base: InMemoryRecordDatabase()), store = MemoryStore(database: late)
        let (mac, drive) = (folder(), folder())
        let hub = HubMemory(folder: mac, config: config(mac), store: store, device: DeviceID("hub"), drive: drive)
        let other = ["iCloud~md~obsidian", "Documents", "Notes"]
        for path in [Self.path, other] { try write("x", "note.md", in: vault(path, in: drive)) }
        try await store.setPlace(XCTUnwrap(VaultPlace.iCloudDrive(at: Self.path)), by: DeviceID("phone"), chosen: true)
        late.holdNext()
        let first = Task { try await hub.vault() }
        while !late.holding { await Task.yield() }
        try await store.setPlace(XCTUnwrap(VaultPlace.iCloudDrive(at: other)), by: DeviceID("phone"), chosen: true)
        let asked = late.fetches
        let second = Task { try await hub.vault() }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(late.fetches, asked)
        late.release()
        _ = try await first.value
        let found = try await second.value
        XCTAssertEqual(plain(found), plain(vault(other, in: drive)))
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: plain(mac)), plain(vault(other, in: drive)))
    }

    /// A vault swapped for a link once it was linked, or any folder above it up to iCloud Drive's own,
    /// leads somewhere else, though a vault of the same path is there: it is let go of whether iCloud answers, says nothing or cannot be asked.
    func testAVaultSwappedForALinkIsLetGo() async throws {
        for above in 0...Self.path.count {
            for answer in ["same", "none", "failed"] {
                let late = LateFetch(base: InMemoryRecordDatabase()), store = MemoryStore(database: late)
                let (mac, drive, outside) = (folder(), folder(), folder())
                let hub = HubMemory(folder: mac, config: config(mac), store: store, device: DeviceID("hub"), drive: drive)
                try write("x", "note.md", in: vault(in: drive))
                try write("secret", "note.md", in: outside.appending(path: Self.path.suffix(above).joined(separator: "/")))
                try await store.setPlace(XCTUnwrap(VaultPlace.iCloudDrive(at: Self.path)), by: DeviceID("phone"), chosen: true)
                try await hub.vault()
                XCTAssertEqual(try allowed(mac), [plain(vault(in: drive))])
                let swapped = vault(Self.path.dropLast(above), in: drive)
                try FileManager.default.removeItem(at: swapped)
                try FileManager.default.createSymbolicLink(atPath: plain(swapped), withDestinationPath: plain(outside))
                if answer != "same" { late.answer(answer == "none" ? [:] : nil) }
                do { try await hub.vault(); XCTFail("followed \(above) \(answer)") } catch HubMemory.Missing.unreadable {}
                XCTAssertFalse(isLink(mac), "\(above) \(answer)")
                XCTAssertEqual(try allowed(mac), [], "\(above) \(answer)")
            }
        }
    }

    /// The rest of the mind's settings stays, a folder of the person's own among them, and settings
    /// that are not JSON are left as they are.
    func testTheRestOfTheMindsSettingsStays() async throws {
        let (mac, drive) = (folder(), folder())
        let file = config(mac).appending(path: "settings.json")
        try write(#"{"model":"x","permissions":{"additionalDirectories":["/theirs"],"deny":["Read(/secret/**)"]}}"#, "settings.json", in: config(mac))
        try write("x", "note.md", in: vault(in: drive))
        let hub = HubMemory(folder: mac, config: config(mac), store: store, device: DeviceID("hub"), drive: drive)
        try await store.setPlace(XCTUnwrap(VaultPlace.iCloudDrive(at: Self.path)), by: DeviceID("phone"), chosen: true)
        try await hub.vault()
        XCTAssertEqual(try allowed(mac), ["/theirs", plain(vault(in: drive))])
        try await store.setPlace(.phone, by: DeviceID("phone"), chosen: true)
        await missing(hub, .onThePhone)
        XCTAssertEqual(try allowed(mac), ["/theirs"])
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        XCTAssertEqual(object["model"] as? String, "x")
        XCTAssertEqual((object["permissions"] as? [String: Any])?["deny"] as? [String], ["Read(/secret/**)"])
        try Data("not json".utf8).write(to: file)
        try await store.setPlace(XCTUnwrap(VaultPlace.iCloudDrive(at: Self.path)), by: DeviceID("phone"), chosen: true)
        do { try await hub.vault(); XCTFail("linked") } catch is MindHome.Unreadable {}
        XCTAssertFalse(isLink(mac))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "not json")
    }

    /// Claude Code misses settings written in the moment it starts, so every look writes them again.
    func testEveryLookWritesTheSettingsAgain() async throws {
        let (mac, drive) = (folder(), folder())
        let hub = HubMemory(folder: mac, config: config(mac), store: store, device: DeviceID("hub"), drive: drive)
        let path = config(mac).appending(path: "settings.json").path(percentEncoded: false)
        func file() throws -> Int? { try FileManager.default.attributesOfItem(atPath: path)[.systemFileNumber] as? Int }
        try write("x", "note.md", in: vault(in: drive))
        for place in [try XCTUnwrap(VaultPlace.iCloudDrive(at: Self.path)), .phone] {
            try await store.setPlace(place, by: DeviceID("phone"), chosen: true)
            _ = try? await hub.vault()
            let (first, text) = (try file(), try String(contentsOfFile: path, encoding: .utf8))
            _ = try? await hub.vault()
            XCTAssertNotEqual(try file(), first)
            XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), text)
        }
    }

    /// With nothing said, a link into iCloud Drive that is no vault's folder is not worked in.
    func testAStandingLinkThatIsNoVaultIsLetGo() async throws {
        let (mac, drive) = (folder(), folder())
        let hub = HubMemory(folder: mac, config: config(mac), store: store, device: DeviceID("hub"), drive: drive)
        let wide = drive.appending(path: "com~apple~CloudDocs", directoryHint: .isDirectory)
        try write("private", "tax.md", in: wide)
        try FileManager.default.createDirectory(at: mac.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: plain(mac), withDestinationPath: plain(wide))
        await missing(hub, .unsaid)
        XCTAssertFalse(isLink(mac))
        XCTAssertEqual(try allowed(mac), [])
        XCTAssertEqual(try text("tax.md", in: wide), "private")
    }

    /// A reason of several lines makes one line of the hub's file, which it goes on taking for its own.
    func testAReasonOfSeveralLinesIsStillTheHubsFile() async throws {
        let late = LateFetch(base: InMemoryRecordDatabase()), store = MemoryStore(database: late)
        let (mac, drive) = (folder(), folder())
        let hub = HubMemory(folder: mac, config: config(mac), store: store, device: DeviceID("hub"), drive: drive)
        try write("x", "note.md", in: vault(in: drive))
        late.answer(nil)
        do { try await hub.vault(); XCTFail("found") } catch HubMemory.Missing.unasked {}
        try await store.setPlace(XCTUnwrap(VaultPlace.iCloudDrive(at: Self.path)), by: DeviceID("phone"), chosen: true)
        try await hub.vault()
        XCTAssertTrue(isLink(mac))
    }

    /// Words somebody added to the hub's own file at the link's name are theirs, and stay.
    func testWordsAddedToTheHeldFileStay() async throws {
        let mac = folder()
        let hub = HubMemory(folder: mac, config: config(mac), store: store, device: DeviceID("hub"), drive: folder())
        await missing(hub, .unsaid)
        let words = try String(contentsOfFile: plain(mac), encoding: .utf8) + "- eggs\n"
        try Data(words.utf8).write(to: URL(filePath: plain(mac)))
        await missing(hub, .inTheWay(plain(mac)))
        XCTAssertEqual(try String(contentsOfFile: plain(mac), encoding: .utf8), words)
    }

    func testManyAskingAtOnceAllFindIt() async throws {
        let (mac, drive) = (folder(), folder())
        let hub = HubMemory(folder: mac, config: config(mac), store: store, device: DeviceID("hub"), drive: drive)
        try write("<p>", "things/a/index.html", in: vault(in: drive))
        try await store.setPlace(XCTUnwrap(VaultPlace.iCloudDrive(at: Self.path)), by: DeviceID("phone"), chosen: true)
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
    private struct Refused: Error, CustomStringConvertible { let description = "refused\nagain" }
    private var hold = false, count = 0, next: Result<[RecordID: Record], any Error>?, waiter: CheckedContinuation<Void, Never>?

    init(base: any RecordDatabase) { self.base = base }

    var fetches: Int { lock.withLock { count } }
    var holding: Bool { lock.withLock { waiter != nil } }
    /// What the next fetch answers instead of what is there; nil is a failure of two lines.
    func answer(_ records: [RecordID: Record]?) { lock.withLock { next = records.map { .success($0) } ?? .failure(Refused()) } }
    func holdNext() { lock.withLock { hold = true } }
    func release() { lock.withLock { defer { waiter = nil }; return waiter }?.resume() }

    func fetch(_ ids: [RecordID], through base: any RecordDatabase) async throws -> [RecordID: Record] {
        if let said = lock.withLock({ count += 1; defer { next = nil }; return next }) { return try said.get() }
        let found = try await base.fetch(ids)
        if lock.withLock({ defer { hold = false }; return hold }) {
            await withCheckedContinuation { next in lock.withLock { waiter = next } }
        }
        return found
    }
}
