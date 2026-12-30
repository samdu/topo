import CloudKit
import TopoCore
import TopoCoreTesting
import XCTest

@testable import Topo

/// Moving the vault's folder from one home to the other. Everything here runs over the in-memory
/// database and a temporary directory standing in for the device: a simulator has no iCloud Drive,
/// so the ubiquity root and the ubiquity answer are injected and the picked folder is an ordinary
/// folder laid out the way the phone's is. Each test asserts the surviving contents of both
/// folders and the baseline, not the order of the calls that got there.
@MainActor
final class VaultMigrationTests: XCTestCase {
    private let phone = DeviceID("phone")
    private let hub = DeviceID("hub")
    private let groceries = VaultPath("Groceries.md")!
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    /// A temporary stand-in for the device: this app's container beside the ubiquity root, laid
    /// out as they are on the phone.
    private struct Device {
        var root: URL
        var local: URL
        var ubiquityRoot: URL
        var obsidianVault: URL
        var iCloudDriveRoot: URL
        var outside: URL
    }

    private func makeDevice() -> Device {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("topo-move-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: root)
        }
        let ubiquity = root.appendingPathComponent("Library/Mobile Documents", isDirectory: true)
        let device = Device(
            root: root,
            local: root.appendingPathComponent("Containers/Data/Application/app/Documents/Vault",
                                               isDirectory: true),
            ubiquityRoot: ubiquity,
            obsidianVault: ubiquity.appendingPathComponent("iCloud~md~obsidian/Documents/Memory",
                                                           isDirectory: true),
            iCloudDriveRoot: ubiquity.appendingPathComponent("com~apple~CloudDocs", isDirectory: true),
            outside: root.appendingPathComponent("Containers/Shared/Elsewhere", isDirectory: true))
        for folder in [device.obsidianVault, device.iCloudDriveRoot, device.outside] {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        return device
    }

    private func memory(_ database: any RecordDatabase, on device: Device,
                        bookmarks: InMemoryBookmarkStore = InMemoryBookmarkStore(),
                        login: LoginLife = LoginLife(), as id: DeviceID = DeviceID("phone"), others: [TopoCore.Device] = [],
                        away: @escaping @Sendable (URL) -> VaultDownloads.Report = { _ in VaultDownloads.Report() },
                        versions: @escaping @Sendable (URL) -> [ConflictVersion] = { _ in [] }, clock: HandClock? = nil) -> Memory {
        let ubiquity = device.ubiquityRoot.standardizedFileURL.path
        return Memory(directory: device.local, store: MemoryStore(database: database), device: id,
                      devices: { others }, versions: versions, bookmarks: bookmarks, ubiquityRoot: device.ubiquityRoot,
                      isUbiquitous: { $0.standardizedFileURL.path.hasPrefix(ubiquity) },
                      warm: { _ in VaultDownloads.Report() }, fetch: { away($0) }, ensureZone: {},
                      now: { [t0] in clock?.now ?? t0 }, login: login)
    }

    // MARK: Looking at folders

    private func text(_ relative: String, in root: URL) -> String? {
        let file = relative.split(separator: "/").reduce(root) { $0.appendingPathComponent(String($1)) }
        guard let data = try? Data(contentsOf: file) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Everything the folder holds, hidden names included, deepest name first, as relative paths.
    /// Nil when the folder itself is not there.
    private func contents(of root: URL) -> [String]? {
        guard FileManager.default.fileExists(atPath: root.standardizedFileURL.path) else { return nil }
        let base = root.standardizedFileURL.path
        guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                                        options: []) else { return [] }
        var out: [String] = []
        for case let url as URL in walk {
            let full = url.standardizedFileURL.path
            guard full.hasPrefix(base + "/") else { continue }
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true { continue }
            out.append(String(full.dropFirst(base.count + 1)))
        }
        return out.sorted()
    }

    private func write(_ text: String, to path: VaultPath, in database: any RecordDatabase,
                       as device: DeviceID, at when: Date) async throws {
        let store = MemoryStore(database: database)
        let writer = try await store.writer(for: device)
        try await writer.write(text, to: path, continuing: store.read(), at: when)
    }

    /// Waits for something the test can observe, failing rather than hanging when it never comes.
    private func eventually(_ what: String, within seconds: TimeInterval = 10,
                            _ condition: @MainActor () throws -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !(try condition()) {
            guard Date() < deadline else { return XCTFail("timed out waiting for \(what)") }
            await Task.yield()
        }
    }

    private func put(_ text: String, at relative: String, in root: URL) {
        let file = relative.split(separator: "/").reduce(root) { $0.appendingPathComponent(String($1)) }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: file)
    }

    // MARK: A move

    func testAMoveCarriesEveryFileAndTheBaselineAndEmptiesTheSource() async throws {
        let device = makeDevice()
        let database = InMemoryRecordDatabase()
        try await write("eggs", to: groceries, in: database, as: hub, at: t0)
        try await write("# Today", to: VaultPath("notes/today.md")!, in: database, as: hub, at: t0)
        let memory = memory(database, on: device)
        await memory.sync()
        XCTAssertEqual(text("Groceries.md", in: device.local), "eggs")

        let refusal = await memory.keepInICloudDrive(device.obsidianVault)

        XCTAssertNil(refusal)
        XCTAssertEqual(text("Groceries.md", in: device.obsidianVault), "eggs")
        XCTAssertEqual(text("notes/today.md", in: device.obsidianVault), "# Today")
        XCTAssertNotNil(text(".topo/mirror.json", in: device.obsidianVault))
        // The source is gone: what was carried, then the folders it left empty, then itself.
        XCTAssertNil(contents(of: device.local))
        XCTAssertNil(memory.stranded)
        XCTAssertNil(memory.moveError)
        XCTAssertEqual(memory.home.folder, device.obsidianVault)
        XCTAssertEqual(memory.homeSummary, "iCloud Drive › Obsidian › Memory")
    }

    /// The commit is the write of the home, and nothing before it has changed the source or said
    /// where the vault is. A commit that will not go leaves the memory where it was.
    func testACommitThatFailsLeavesTheHomeAndTheFilesWhereTheyWere() async throws {
        let device = makeDevice()
        let database = InMemoryRecordDatabase()
        try await write("eggs", to: groceries, in: database, as: hub, at: t0)
        let bookmarks = InMemoryBookmarkStore()
        let memory = memory(database, on: device, bookmarks: bookmarks)
        await memory.sync()
        struct Refused: Error, CustomStringConvertible { var description = "the keychain said no" }
        bookmarks.refuseSave = Refused()

        let refusal = await memory.keepInICloudDrive(device.obsidianVault)

        XCTAssertNotNil(refusal)
        XCTAssertEqual(memory.home, .local)
        XCTAssertEqual(text("Groceries.md", in: device.local), "eggs")
        XCTAssertNotNil(text(".topo/mirror.json", in: device.local))
        XCTAssertNil(try bookmarks.load())
    }

    /// A destination that cannot be written stops the move before the commit, and the source is
    /// exactly as it was.
    func testACopyThatCannotBeWrittenLeavesTheHomeAndTheFilesWhereTheyWere() async throws {
        let device = makeDevice()
        let database = InMemoryRecordDatabase()
        try await write("eggs", to: VaultPath("notes/today.md")!, in: database, as: hub, at: t0)
        let memory = memory(database, on: device)
        await memory.sync()
        let shut = device.obsidianVault.appendingPathComponent("notes", isDirectory: true)
        try FileManager.default.createDirectory(at: shut, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: shut.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: shut.path)
        }

        let refusal = await memory.keepInICloudDrive(device.obsidianVault)

        XCTAssertEqual(refusal, "notes/today.md could not be written into the new folder, "
                       + "so the memory stayed where it was")
        XCTAssertEqual(memory.home, .local)
        XCTAssertEqual(text("notes/today.md", in: device.local), "eggs")
    }

    /// After the commit the home has moved, and a file the cleanup carried and could not take
    /// away is something to say rather than a reason to put the memory back.
    func testAFileTheCleanupCannotTakeAwayLeavesTheHomeMovedAndSaysSo() async throws {
        let device = makeDevice()
        let database = InMemoryRecordDatabase()
        try await write("eggs", to: VaultPath("notes/today.md")!, in: database, as: hub, at: t0)
        let memory = memory(database, on: device)
        await memory.sync()
        // A folder the file can be read out of and not unlinked from: read and execute, no write.
        let shut = device.local.appendingPathComponent("notes", isDirectory: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: shut.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: shut.path)
        }

        let moved = await memory.keepInICloudDrive(device.obsidianVault)

        XCTAssertNil(moved)
        XCTAssertEqual(memory.home.folder, device.obsidianVault)
        XCTAssertEqual(text("notes/today.md", in: device.obsidianVault), "eggs")
        let stranded = try XCTUnwrap(memory.stranded)
        XCTAssertEqual(stranded.names, ["notes/today.md"])
        XCTAssertTrue(memory.summary.contains("the old copy is still on this iPhone"))

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: shut.path)
        await memory.removeStranded()
        XCTAssertNil(memory.stranded)
        XCTAssertNil(contents(of: device.local))
    }

    /// A retry of the old copy's removal that a sign-out lands under writes nothing back: the row
    /// and the folder's grant were the login's that went.
    func testARetryLandingAfterASignOutBringsNoOldCopyBack() async throws {
        let device = makeDevice()
        let database = InMemoryRecordDatabase()
        try await write("eggs", to: VaultPath("notes/today.md")!, in: database, as: hub, at: t0)
        let login = LoginLife()
        let memory = memory(database, on: device, login: login)
        await memory.sync()
        let shut = device.local.appendingPathComponent("notes", isDirectory: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: shut.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: shut.path)
        }
        _ = await memory.keepInICloudDrive(device.obsidianVault)
        XCTAssertNotNil(memory.stranded)

        let parked = Parked()
        memory.emptyAgain = { _, names in
            await parked.wait()
            return names
        }
        let retry = Task { await memory.removeStranded() }
        let deadline = Date().addingTimeInterval(10)
        while !(await parked.waiting) {
            guard Date() < deadline else { return XCTFail("timed out waiting for the retry to be parked") }
            await Task.yield()
        }
        // A sign-out's steps, as `SignOut` takes them.
        login.moveEpoch()
        memory.forget()
        login.runTeardowns()
        await parked.release()
        await retry.value
        XCTAssertNil(memory.stranded, "the last login's old copy came back after the sign-out")
        XCTAssertNil(memory.moveError)
    }

    /// The same retry refused after the sign-out says nothing either: its failure was the last
    /// login's, and the sign-out cleared the line it would go on.
    func testARetryRefusedAfterASignOutSaysNothing() async throws {
        let device = makeDevice()
        let database = InMemoryRecordDatabase()
        try await write("eggs", to: VaultPath("notes/today.md")!, in: database, as: hub, at: t0)
        let login = LoginLife()
        let memory = memory(database, on: device, login: login)
        await memory.sync()
        let shut = device.local.appendingPathComponent("notes", isDirectory: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: shut.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: shut.path)
        }
        _ = await memory.keepInICloudDrive(device.obsidianVault)
        XCTAssertNotNil(memory.stranded)

        let parked = Parked()
        memory.emptyAgain = { _, _ in
            await parked.wait()
            throw CocoaError(.fileWriteNoPermission)
        }
        let retry = Task { await memory.removeStranded() }
        let deadline = Date().addingTimeInterval(10)
        while !(await parked.waiting) {
            guard Date() < deadline else { return XCTFail("timed out waiting for the retry to be parked") }
            await Task.yield()
        }
        // A sign-out's steps, as `SignOut` takes them.
        login.moveEpoch()
        memory.forget()
        login.runTeardowns()
        await parked.release()
        await retry.value
        XCTAssertNil(memory.stranded, "the last login's old copy came back after the sign-out")
        XCTAssertNil(memory.moveError, "the last login's refused retry was said after the sign-out")
    }

    /// A name the transfer skipped on purpose was never the memory's to move, so it does not
    /// strand the folder. Reported as left behind it would say the old copy is still there when
    /// the memory has entirely gone — and offer a control to delete the person's own files.
    func testObsidiansOwnFolderDoesNotStrandTheSource() async throws {
        let device = makeDevice()
        let database = InMemoryRecordDatabase()
        try await write("eggs", to: groceries, in: database, as: hub, at: t0)
        let memory = memory(database, on: device)
        await memory.sync()
        put("{}", at: ".obsidian/appearance.json", in: device.local)

        let moved = await memory.keepInICloudDrive(device.obsidianVault)

        XCTAssertNil(moved)
        XCTAssertNil(memory.stranded)
        XCTAssertFalse(memory.summary.contains("the old copy"))
        // The folder is not taken away while something of somebody's is still in it.
        XCTAssertEqual(text(".obsidian/appearance.json", in: device.local), "{}")
        XCTAssertNil(text("Groceries.md", in: device.local))
    }

    /// A folder in iCloud Drive is every device's: the way out of it takes a copy, and leaves it whole.
    func testLeavingTheFolderTakesNothingOutOfIt() async throws {
        let device = makeDevice()
        let database = InMemoryRecordDatabase()
        try await write("eggs", to: VaultPath("notes/today.md")!, in: database, as: hub, at: t0)
        let memory = memory(database, on: device)
        await memory.sync()
        let moved = await memory.keepInICloudDrive(device.obsidianVault)
        XCTAssertNil(moved)
        put("{}", at: ".obsidian/appearance.json", in: device.obsidianVault)
        let before = contents(of: device.obsidianVault)

        let back = await memory.keepOnThisPhone()

        XCTAssertNil(back)
        XCTAssertEqual(memory.home, .local)
        XCTAssertEqual(text("notes/today.md", in: device.local), "eggs")
        XCTAssertNil(memory.stranded)
        XCTAssertEqual(contents(of: device.obsidianVault), before)
    }

    /// The source is held under a coordinated write from before the first file is read until the
    /// home has moved, so an editor's save does not land in the middle of the copy: it either
    /// went in before, and is carried, or waits and lands in a folder the memory has left.
    func testTheCopyWaitsForACoordinatedWriteOnTheSource() async throws {
        let device = makeDevice()
        let database = InMemoryRecordDatabase()
        try await write("eggs", to: groceries, in: database, as: hub, at: t0)
        let memory = memory(database, on: device)
        await memory.sync()

        let held = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { [local = device.local] in
            var failure: NSError?
            NSFileCoordinator().coordinate(writingItemAt: local, options: [], error: &failure) { url in
                held.signal()
                // The editor's save, made while this write is held.
                try? Data("eggs, milk".utf8)
                    .write(to: url.appendingPathComponent("Groceries.md"), options: .atomic)
                _ = release.wait(timeout: .now() + 10)
            }
        }
        XCTAssertEqual(held.wait(timeout: .now() + 10), .success)

        let move = Task { [phone, t0] in
            try await VaultMigration.move(from: device.local, to: device.obsidianVault, device: phone, at: t0, emptying: true) {}
        }
        // While the write is held the copy cannot have run: nothing of it is in the destination.
        for _ in 0..<200 { await Task.yield() }
        XCTAssertNil(text("Groceries.md", in: device.obsidianVault))
        release.signal()

        _ = try await move.value
        // What the editor wrote is what was carried, whole.
        XCTAssertEqual(text("Groceries.md", in: device.obsidianVault), "eggs, milk")
    }

    /// The baseline travels with the files, so what the folder had been shown is still what its
    /// next local change continues from. A revision another device wrote while the move ran stays
    /// concurrent with the person's edit instead of being re-parented or swallowed.
    func testTheBaselineTravelsSoAConcurrentRevisionStaysConcurrent() async throws {
        let device = makeDevice()
        let database = InMemoryRecordDatabase()
        try await write("eggs", to: groceries, in: database, as: hub, at: t0)
        let memory = memory(database, on: device)
        await memory.sync()
        let heads = try await MemoryStore(database: database).read().heads(of: groceries)
        let shown = try XCTUnwrap(heads.first)

        // The person edits in Files; the hub writes its own second revision; then the move runs.
        put("eggs, milk", at: "Groceries.md", in: device.local)
        try await write("eggs, bread", to: groceries, in: database, as: hub,
                        at: t0.addingTimeInterval(60))

        let moved = await memory.keepInICloudDrive(device.obsidianVault)
        XCTAssertNil(moved)
        await memory.sync()

        let vault = try await MemoryStore(database: database).read()
        let mine = vault.notes.values.filter { $0.ref.device == phone && $0.path == groceries }
        XCTAssertEqual(mine.count, 1)
        let written = try XCTUnwrap(mine.first)
        XCTAssertEqual(written.text, "eggs, milk")
        // From the heads the folder was shown before the move, not from what the store holds now.
        XCTAssertEqual(written.parents, [shown])
        // Both survive in the folder: one is the file, the other a conflict copy beside it.
        let names = try XCTUnwrap(contents(of: device.obsidianVault))
        XCTAssertTrue(names.contains("Groceries.md"))
        XCTAssertTrue(names.contains { $0.contains("Conflicted copy") })
    }

    /// In iCloud Drive the folder is the only copy: a note made there goes to no record, the mirror's
    /// baseline is left as it is, and Topo's look is read off the folder all the same. Back on the
    /// device the mirror goes on from that baseline, and the note is a revision.
    func testNothingOfAFolderInICloudDriveGoesToTheStoreUntilItComesBack() async throws {
        let device = makeDevice()
        let database = InMemoryRecordDatabase()
        try await write("eggs", to: groceries, in: database, as: hub, at: t0)
        let memory = memory(database, on: device)
        await memory.sync()
        let moved = await memory.keepInICloudDrive(device.obsidianVault)
        XCTAssertNil(moved)
        let baseline = text(".topo/mirror.json", in: device.obsidianVault)
        XCTAssertNotNil(baseline)

        // Obsidian makes a note, which is an empty file, and another device writes to the store.
        put("", at: "Untitled.md", in: device.obsidianVault)
        put("eggs, milk", at: "Groceries.md", in: device.obsidianVault)
        put(#"{"bubble": {"cornerRadius": 3}}"#, at: "look.json", in: device.obsidianVault)
        put("<p>", at: "things/a/index.html", in: device.obsidianVault)
        try await write("bread", to: VaultPath("Elsewhere.md")!, in: database, as: hub, at: t0)
        await memory.sync()

        XCTAssertNil(memory.lastError)
        XCTAssertNotNil(memory.lastSync)
        XCTAssertEqual(memory.look.bubble.cornerRadius, 3)
        XCTAssertEqual(memory.things.map(\.slug), ["a"])
        let untitled = VaultPath("Untitled.md")!
        var vault = try await MemoryStore(database: database).read()
        XCTAssertNil(vault.text(at: untitled))
        XCTAssertEqual(vault.text(at: groceries), "eggs")
        XCTAssertNil(text("Elsewhere.md", in: device.obsidianVault))
        XCTAssertEqual(text(".topo/mirror.json", in: device.obsidianVault), baseline)

        let back = await memory.keepOnThisPhone()
        XCTAssertNil(back)
        XCTAssertEqual(text("Untitled.md", in: device.local), "")
        XCTAssertEqual(text("Elsewhere.md", in: device.local), "bread")
        vault = try await MemoryStore(database: database).read()
        XCTAssertEqual(vault.text(at: untitled), "")
        XCTAssertEqual(vault.text(at: groceries), "eggs, milk")
        XCTAssertFalse(vault.isForked(groceries))
    }

    /// One deleted on another device, or not arrived, is no empty memory, and is not made again.
    func testAFolderThatHasGoneIsNotMadeAgain() async throws {
        let device = makeDevice()
        let memory = memory(InMemoryRecordDatabase(), on: device)
        await memory.sync()
        let moved = await memory.keepInICloudDrive(device.iCloudDriveRoot)
        XCTAssertNil(moved)
        let made = try XCTUnwrap(memory.home.folder)
        try FileManager.default.removeItem(at: made)
        await memory.sync()
        XCTAssertFalse(FileManager.default.fileExists(atPath: made.path))
        XCTAssertNotNil(memory.lastError)
    }

    // MARK: Two devices

    /// The same iCloud Drive, seen from a second device.
    private func second(_ first: Device) -> Device {
        var device = first
        device.local = first.root.appendingPathComponent("Containers/Data/Application/second/Documents/Vault", isDirectory: true)
        return device
    }

    /// A second device is asked for the folder the first keeps, and once in it the two have one memory:
    /// what the first changed and deleted since stands, and what only the second had arrives.
    func testASecondDeviceJoinsTheFolder() async throws {
        let device = makeDevice(), other = second(device)
        let database = InMemoryRecordDatabase()
        for name in ["Groceries.md", "Old.md", "Gone.md"] { try await write("eggs", to: VaultPath(name)!, in: database, as: hub, at: t0) }
        let clock = HandClock(t0)
        let phone = memory(database, on: device, clock: clock), pad = memory(database, on: other, as: DeviceID("pad"))
        await phone.sync()
        let moved = await phone.keepInICloudDrive(device.obsidianVault)
        XCTAssertNil(moved)
        put("eggs, milk", at: "Groceries.md", in: device.obsidianVault)
        try FileManager.default.removeItem(at: device.obsidianVault.appendingPathComponent("Gone.md"))

        await pad.sync()
        let vault = try XCTUnwrap(VaultPlace.iCloudDrive(at: ["iCloud~md~obsidian", "Documents", "Memory"]))
        XCTAssertEqual(pad.offer, .join(vault))
        put("the pad's", at: "Pad.md", in: other.local)
        let joined = await pad.keepInICloudDrive(device.obsidianVault)

        XCTAssertNil(joined)
        XCTAssertNil(pad.offer)
        XCTAssertNil(pad.elsewhere)
        XCTAssertNil(contents(of: other.local))
        XCTAssertEqual(contents(of: device.obsidianVault), [".topo/carried.json", ".topo/mirror.json", "Groceries.md", "Old.md", "Pad.md"])
        XCTAssertEqual(text("Groceries.md", in: device.obsidianVault), "eggs, milk")

        // Taken back to Topo's own storage on the pad, it is for the phone too, with what the folder held.
        let back = await pad.keepOnThisPhone()
        XCTAssertNil(back)
        XCTAssertEqual(contents(of: device.obsidianVault), [".topo/carried.json", ".topo/mirror.json", "Groceries.md", "Old.md", "Pad.md"])
        let said = try await MemoryStore(database: database).place()
        XCTAssertEqual(said, .phone)
        // Written in the folder after the pad took its copy, and before the phone has heard.
        put("late", at: "Late.md", in: device.obsidianVault)
        clock.now += 61
        await phone.sync()
        try await eventually("the phone to follow") { phone.home == .local && phone.lastSync == clock.now && !phone.isMoving }
        XCTAssertEqual(text("Groceries.md", in: device.local), "eggs, milk")
        XCTAssertEqual(text("Pad.md", in: device.local), "the pad's")
        XCTAssertNil(text("Gone.md", in: device.local))
        XCTAssertFalse((contents(of: device.local) ?? []).contains { $0.contains("Conflicted copy") })
        XCTAssertNil(phone.elsewhere)
        XCTAssertEqual(text("Late.md", in: device.local), "late")
        try await eventually("the phone's to reach the store") { phone.lastReport?.pushed.map(\.string) == ["Late.md"] }
    }

    /// Back in Topo's own storage, what is changed and deleted there stands when the same folder is
    /// chosen again: what the folder last held is what each is weighed by.
    func testTheSameFolderChosenAgainTakesWhatWasDoneSince() async throws {
        let device = makeDevice()
        let database = InMemoryRecordDatabase()
        for name in ["Groceries.md", "Gone.md"] { try await write("eggs", to: VaultPath(name)!, in: database, as: hub, at: t0) }
        let memory = memory(database, on: device)
        await memory.sync()
        _ = await memory.keepInICloudDrive(device.obsidianVault)
        put("eggs, milk", at: "Groceries.md", in: device.obsidianVault)
        let back = await memory.keepOnThisPhone()
        XCTAssertNil(back)
        put("eggs, milk, tea", at: "Groceries.md", in: device.local)
        try FileManager.default.removeItem(at: device.local.appendingPathComponent("Gone.md"))
        let again = await memory.keepInICloudDrive(device.obsidianVault)
        XCTAssertNil(again)
        XCTAssertEqual(contents(of: device.obsidianVault), [".topo/carried.json", ".topo/mirror.json", "Groceries.md"])
        XCTAssertEqual(text("Groceries.md", in: device.obsidianVault), "eggs, milk, tea")
        XCTAssertNil(contents(of: device.local))
    }

    /// A sign-out while a move still waits for the turn in flight ends both, and the choice goes with it:
    /// the next sign-in says nothing for the other devices to follow.
    func testASignOutAsTheWayBackBeginsNeitherSticksNorChooses() async throws {
        let device = makeDevice()
        let database = InMemoryRecordDatabase()
        try await write("eggs", to: groceries, in: database, as: hub, at: t0)
        let bookmarks = InMemoryBookmarkStore()
        let memory = memory(database, on: device, bookmarks: bookmarks)
        await memory.sync()
        _ = await memory.keepInICloudDrive(device.obsidianVault)
        let set = try await MemoryStore(database: database).place()
        let turn = Turn()
        memory.writer = turn
        let back = Task { await memory.keepOnThisPhone() }
        try await eventually("the move to wait for the turn") { turn.waiting }
        memory.forget()
        turn.end()
        _ = await back.value
        try await eventually("the sign-out to finish") { try bookmarks.load() == nil && !FileManager.default.fileExists(atPath: device.local.path) }
        XCTAssertFalse(memory.isMoving)
        memory.signedIn()
        await memory.sync()
        let said = try await MemoryStore(database: database).place()
        XCTAssertNotNil(set)
        XCTAssertEqual(said, set)
        XCTAssertEqual(memory.elsewhere, set)
    }

    /// A turn in flight that a move waits for.
    private final class Turn: VaultWriter {
        private var move: CheckedContinuation<Void, Never>?
        var waiting: Bool { move != nil }
        func pause() async { await withCheckedContinuation { move = $0 } }
        func resume() {}
        func end() { move?.resume(); move = nil }
    }

    /// The way back is not said while the store lacks what the folder held: the others would fill from it.
    func testTheWayBackIsNotSaidBeforeTheStoreHasIt() async throws {
        let device = makeDevice()
        let database = InMemoryRecordDatabase()
        let memory = memory(database, on: device)
        await memory.sync()
        _ = await memory.keepInICloudDrive(device.obsidianVault)
        let vault = try await MemoryStore(database: database).place()
        _ = try await database.save(Record(type: Note.recordType, id: RecordID("note/other/1")))
        let back = await memory.keepOnThisPhone()
        XCTAssertNil(back)
        XCTAssertNotNil(memory.lastError, "the sync went through, so this shows nothing")
        let said = try await MemoryStore(database: database).place()
        XCTAssertNotNil(vault)
        XCTAssertEqual(said, vault)
    }

    /// Put off, the folder the memory is set to is asked for again at the next launch.
    func testNotNowToTheSetFolderHoldsForALaunch() async throws {
        let device = makeDevice()
        let database = InMemoryRecordDatabase()
        let vault = try XCTUnwrap(VaultPlace.iCloudDrive(at: ["iCloud~md~obsidian", "Documents", "Memory"]))
        try await MemoryStore(database: database).setPlace(vault, by: DeviceID("first"), chosen: true)
        for _ in 0..<2 {
            let launch = memory(database, on: device)
            await launch.sync()
            XCTAssertEqual(launch.offer, .join(vault))
            launch.answer(.join(vault))
            XCTAssertNil(launch.offer)
        }
    }

    /// Another folder than the one that is set takes the person's word, which changes it for every device.
    func testAFolderThatPartsTheDevicesIsAskedAbout() async throws {
        let device = makeDevice(), other = second(device)
        let database = InMemoryRecordDatabase()
        let clock = HandClock(t0)
        let phone = memory(database, on: device, clock: clock), pad = memory(database, on: other, as: DeviceID("pad"))
        await phone.sync()
        _ = await phone.keepInICloudDrive(device.obsidianVault)
        let vault = try XCTUnwrap(phone.home.folder.flatMap { VaultHome.place(of: $0, ubiquityRoot: device.ubiquityRoot) })
        let apart = await pad.parts(device.iCloudDriveRoot), same = await pad.parts(device.obsidianVault)
        XCTAssertEqual(apart, vault)
        XCTAssertNil(same)

        put("the phone's", at: "Phone.md", in: device.obsidianVault)
        let shared = await pad.keepInICloudDrive(device.obsidianVault)
        XCTAssertNil(shared)
        let changed = await pad.keepInICloudDrive(device.iCloudDriveRoot)
        XCTAssertNil(changed)
        clock.now += 61
        await phone.sync()
        try await eventually("the phone to hear") { phone.elsewhere != nil }
        let made = try XCTUnwrap(pad.home.folder)
        // The pad deletes one it brought, and the phone goes on writing in the folder before.
        try FileManager.default.removeItem(at: made.appendingPathComponent("Phone.md"))
        put("later", at: "Later.md", in: device.obsidianVault)
        let joined = await phone.keepInICloudDrive(device.iCloudDriveRoot)
        XCTAssertNil(joined)
        XCTAssertEqual(phone.home.folder, made)
        XCTAssertNil(phone.elsewhere)
        XCTAssertEqual(text("Later.md", in: made), "later")
        XCTAssertNil(text("Phone.md", in: made), "a note deleted in the new folder came back")
        XCTAssertEqual(text("Phone.md", in: device.obsidianVault), "the phone's", "the folder before is left whole")
    }

    /// A folder picked straight from Topo's own storage, other than the one that is set, takes what this
    /// device has and changes it for every device; the folder before is left whole.
    func testAnotherFolderChosenFromToposStorageIsTheOneForAll() async throws {
        let device = makeDevice(), other = second(device)
        let database = InMemoryRecordDatabase()
        try await write("eggs", to: groceries, in: database, as: hub, at: t0)
        let phone = memory(database, on: device), pad = memory(database, on: other, as: DeviceID("pad"))
        await phone.sync()
        _ = await phone.keepInICloudDrive(device.obsidianVault)
        await pad.sync()
        let chosen = await pad.keepInICloudDrive(device.iCloudDriveRoot)
        XCTAssertNil(chosen)
        let made = try XCTUnwrap(pad.home.folder)
        XCTAssertEqual(text("Groceries.md", in: made), "eggs")
        XCTAssertEqual(text("Groceries.md", in: device.obsidianVault), "eggs")
        let said = try await MemoryStore(database: database).place()
        XCTAssertEqual(said, VaultHome.place(of: made, ubiquityRoot: device.ubiquityRoot))
    }

    /// What another device wrote and could not be kept is said, and the pass's own work stands.
    func testAVersionThatCannotBeKeptIsSaid() async throws {
        let device = makeDevice()
        let nowhere = device.root.appendingPathComponent("nowhere")
        let memory = memory(InMemoryRecordDatabase(), on: device, versions: { [t0] url in
            url.lastPathComponent == "Groceries.md" ? [ConflictVersion(url: nowhere, date: t0, device: "iPad") {}] : []
        })
        await memory.sync()
        _ = await memory.keepInICloudDrive(device.obsidianVault)
        put("from the phone", at: "Groceries.md", in: device.obsidianVault)
        await memory.sync()
        XCTAssertEqual(memory.lastError?.message.contains("Groceries.md"), true)
        XCTAssertNotNil(memory.lastSync)
        XCTAssertEqual(memory.conflicts, [])
    }

    /// A folder iCloud has not brought whole says nothing of what it holds, and nothing goes into it.
    func testAFolderNotAllHereIsNotMovedInto() async throws {
        let device = makeDevice()
        let database = InMemoryRecordDatabase()
        try await write("eggs", to: groceries, in: database, as: hub, at: t0)
        let memory = memory(database, on: device, away: { _ in VaultDownloads.Report(asked: ["Groceries.md"]) })
        await memory.sync()
        let refused = await memory.keepInICloudDrive(device.obsidianVault)
        XCTAssertNotNil(refused)
        XCTAssertEqual(memory.home, .local)
        XCTAssertEqual(contents(of: device.obsidianVault), [])
        XCTAssertEqual(text("Groceries.md", in: device.local), "eggs")
    }

    /// What two devices wrote of one file at once are both in the folder after a pass.
    func testAPassKeepsBothOfTwoEditsAtOnce() async throws {
        let device = makeDevice()
        let theirs = device.root.appendingPathComponent("version")
        try Data("from the pad".utf8).write(to: theirs)
        let memory = memory(InMemoryRecordDatabase(), on: device, versions: { [t0] url in
            guard url.lastPathComponent == "Groceries.md", FileManager.default.fileExists(atPath: theirs.path) else { return [] }
            return [ConflictVersion(url: theirs, date: t0, device: "iPad") { try FileManager.default.removeItem(at: theirs) }]
        })
        await memory.sync()
        _ = await memory.keepInICloudDrive(device.obsidianVault)
        put("from the phone", at: "Groceries.md", in: device.obsidianVault)
        await memory.sync()
        XCTAssertNil(memory.lastError)
        XCTAssertEqual(text("Groceries.md", in: device.obsidianVault), "from the phone")
        let copy = try XCTUnwrap(memory.conflicts.first)
        XCTAssertEqual(text(copy.string, in: device.obsidianVault), "from the pad")
        XCTAssertFalse(FileManager.default.fileExists(atPath: theirs.path))
    }

    /// A second device is what makes the question: another phone, pad or Mac lately used, while the
    /// memory is on this one alone. It is asked once.
    func testASecondDeviceIsAskedAboutOnce() async throws {
        func other(_ id: String, _ kind: TopoCore.Device.Kind, seen: TimeInterval = 0) -> TopoCore.Device {
            TopoCore.Device(id: DeviceID(id), name: id, kind: kind, publicKey: "", registeredAt: t0, seenAt: t0.addingTimeInterval(-seen))
        }
        let alone = memory(InMemoryRecordDatabase(), on: makeDevice(),
                           others: [other("phone", .phone), other("Watch", .watch), other("TV", .tv), other("Old iPad", .pad, seen: 40 * 86400)])
        await alone.sync()
        XCTAssertNil(alone.offer)
        let memory = memory(InMemoryRecordDatabase(), on: makeDevice(), others: [other("phone", .phone), other("Mac", .mac), other("iPad", .pad)])
        await memory.sync()
        XCTAssertEqual(memory.offer, .share(["Mac", "iPad"]))
        memory.answer(.share(["Mac", "iPad"]))
        XCTAssertNil(memory.offer)
    }

    /// The way back is the same operation with the folders swapped, and the baseline comes back
    /// with the files.
    func testTheWayBackBringsTheFilesAndTheBaseline() async throws {
        let device = makeDevice()
        let database = InMemoryRecordDatabase()
        try await write("eggs", to: groceries, in: database, as: hub, at: t0)
        let bookmarks = InMemoryBookmarkStore()
        let memory = memory(database, on: device, bookmarks: bookmarks)
        await memory.sync()
        let moved = await memory.keepInICloudDrive(device.obsidianVault)
        XCTAssertNil(moved)

        let refusal = await memory.keepOnThisPhone()

        XCTAssertNil(refusal)
        XCTAssertEqual(memory.home, .local)
        XCTAssertNil(try bookmarks.load())
        XCTAssertEqual(text("Groceries.md", in: device.local), "eggs")
        XCTAssertNotNil(text(".topo/mirror.json", in: device.local))
        XCTAssertEqual(text("Groceries.md", in: device.obsidianVault), "eggs")
    }

    // MARK: Every control against every home

    /// A lost home's one way back. There is no folder to read — that is what lost means — so
    /// nothing is carried: the bookmark goes and the folder fills from the store, where every
    /// revision is. Before this, the control the screen offers for a lost home did nothing at
    /// all and said nothing.
    func testALostHomeComesBackToThisPhone() async throws {
        let device = makeDevice()
        let database = InMemoryRecordDatabase()
        try await write("eggs", to: groceries, in: database, as: hub, at: t0)
        let bookmarks = InMemoryBookmarkStore(Data("not a bookmark".utf8))
        let memory = memory(database, on: device, bookmarks: bookmarks)
        await memory.sync()
        guard case .lost = memory.home else { return XCTFail("the home is \(memory.home)") }

        let back = await memory.keepOnThisPhone()

        XCTAssertNil(back)
        XCTAssertEqual(memory.home, .local)
        XCTAssertNil(try bookmarks.load())
        XCTAssertEqual(text("Groceries.md", in: device.local), "eggs")
        XCTAssertNil(memory.stranded)
        XCTAssertNil(memory.moveError)
    }

    /// Picking a second folder while the memory already lives in a first one is a move between
    /// them. One that read the source off this app's own folder would carry an empty folder and
    /// leave the memory in the first.
    func testPickingASecondFolderTakesTheMemoryFromTheFirst() async throws {
        let device = makeDevice()
        let database = InMemoryRecordDatabase()
        try await write("eggs", to: groceries, in: database, as: hub, at: t0)
        let memory = memory(database, on: device)
        await memory.sync()
        let first = await memory.keepInICloudDrive(device.obsidianVault)
        XCTAssertNil(first)

        let second = await memory.keepInICloudDrive(device.iCloudDriveRoot)

        XCTAssertNil(second)
        let made = device.iCloudDriveRoot
            .appendingPathComponent("Obsidian/\(VaultHome.vaultName())", isDirectory: true)
        XCTAssertEqual(memory.home.folder, made)
        XCTAssertEqual(text("Groceries.md", in: made), "eggs")
        XCTAssertNotNil(text(".topo/mirror.json", in: made))
        // The first folder is left as it was: another device can still be in it.
        XCTAssertEqual(text("Groceries.md", in: device.obsidianVault), "eggs")
        XCTAssertNil(memory.stranded)
    }

    /// The person's Mac finds the folder by what the phone says of it, at each place it is kept.
    func testThePhoneSaysWhereTheFolderIs() async throws {
        let device = makeDevice()
        let database = PlaceSaves()
        let store = MemoryStore(database: database)
        let memory = memory(database, on: device)
        await memory.sync()
        let atFirst = try await store.place()
        XCTAssertEqual(atFirst, .phone)
        let before = memory.passes
        await database.watch { memory.passes }

        let refused = await memory.keepInICloudDrive(device.obsidianVault)
        XCTAssertNil(refused)
        let moved = try await store.place()
        XCTAssertEqual(moved, .iCloudDrive(["iCloud~md~obsidian", "Documents", "Memory"]))
        // By the move itself, after the pass it begins with and before the one it ends with.
        let said = await database.said
        XCTAssertEqual(said, [before + 1])
    }

    /// A second device made primary keeps its memory on itself, and the Mac stays in the first's folder.
    func testASecondDevicesOwnMemoryLeavesTheFirstsFolderSaid() async throws {
        let database = InMemoryRecordDatabase()
        let store = MemoryStore(database: database)
        let vault = try XCTUnwrap(VaultPlace.iCloudDrive(at: ["iCloud~md~obsidian", "Documents", "Memory"]))
        try await store.setPlace(vault, by: DeviceID("first"))
        let memory = memory(database, on: makeDevice())
        await memory.sync()
        XCTAssertNil(memory.lastError)
        XCTAssertEqual(memory.home, .local)
        let said = try await store.place()
        XCTAssertEqual(said, vault)
    }

    /// A damaged record stops every sync, and not the word of where the folder is.
    func testThePhoneSaysWhereTheFolderIsWhileNoSyncSucceeds() async throws {
        let device = makeDevice()
        let database = InMemoryRecordDatabase()
        _ = try await database.save(Record(type: Note.recordType, id: RecordID("note/other/1")))
        let memory = memory(database, on: device)
        await memory.sync()
        XCTAssertNotNil(memory.lastError, "the sync went through, so this shows nothing")
        let said = try await MemoryStore(database: database).place()
        XCTAssertEqual(said, .phone)
    }

    /// Picking again is the way back to a folder that could not be reached: the memory is in it, so
    /// nothing is carried.
    func testAPickWhileTheHomeIsLostTakesTheFolderAsItIs() async throws {
        let device = makeDevice()
        let database = InMemoryRecordDatabase()
        try await write("old", to: groceries, in: database, as: hub, at: t0)
        let bookmarks = InMemoryBookmarkStore(Data("not a bookmark".utf8))
        let memory = memory(database, on: device, bookmarks: bookmarks)
        await memory.sync()
        put("eggs", at: "Groceries.md", in: device.obsidianVault)

        let nowhere = await memory.keepInICloudDrive(device.iCloudDriveRoot)
        XCTAssertEqual(nowhere, "there is no \(VaultHome.vaultName()) folder there")
        let taken = await memory.keepInICloudDrive(device.obsidianVault)

        XCTAssertNil(taken)
        XCTAssertEqual(memory.home.folder, device.obsidianVault)
        XCTAssertNotNil(memory.lastSync)
        XCTAssertEqual(contents(of: device.obsidianVault), ["Groceries.md"])
        XCTAssertEqual(text("Groceries.md", in: device.obsidianVault), "eggs")
    }

    /// A sign-out during a move waits the move out. Its cleanup clears the bookmark and takes
    /// the folder away, and either between the copy and the commit is a move committing a home
    /// the sign-out has just dropped — a signed-out phone holding a live grant on the person's
    /// iCloud Drive folder.
    func testASignOutDuringAMoveWaitsItOutAndStillTakesEverything() async throws {
        let device = makeDevice()
        let database = InMemoryRecordDatabase()
        try await write("eggs", to: groceries, in: database, as: hub, at: t0)
        let bookmarks = InMemoryBookmarkStore()
        let memory = memory(database, on: device, bookmarks: bookmarks)
        await memory.sync()

        // At the commit, with every file copied.
        let held = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        bookmarks.saving = {
            held.signal()
            _ = release.wait(timeout: .now() + 10)
        }
        let move = Task { await memory.keepInICloudDrive(device.obsidianVault) }
        // Off the main thread, which the move needs.
        let reached = await withCheckedContinuation { waited in
            DispatchQueue.global().async { waited.resume(returning: held.wait(timeout: .now() + 10)) }
        }
        XCTAssertEqual(reached, .success)
        bookmarks.saving = nil
        memory.forget()
        release.signal()
        _ = await move.value
        // The sign-out's cleanup runs after the move, whatever the move committed.
        try await eventually("the sign-out to finish") { try bookmarks.load() == nil }
        await memory.sync()

        XCTAssertNil(try bookmarks.load())
        XCTAssertEqual(memory.home, .local)
        XCTAssertNil(contents(of: device.local))
        XCTAssertEqual(text("Groceries.md", in: device.obsidianVault), "eggs")
    }

    // MARK: Picks the app will not take

    func testAPickOutsideICloudDriveIsRefusedAndChangesNothing() async throws {
        let device = makeDevice()
        let database = InMemoryRecordDatabase()
        try await write("eggs", to: groceries, in: database, as: hub, at: t0)
        let bookmarks = InMemoryBookmarkStore()
        let memory = memory(database, on: device, bookmarks: bookmarks)
        await memory.sync()

        let refusal = await memory.keepInICloudDrive(device.outside)

        XCTAssertEqual(refusal, VaultHome.Refusal.notInICloudDrive.reason)
        XCTAssertEqual(memory.home, .local)
        XCTAssertNil(try bookmarks.load())
        XCTAssertEqual(text("Groceries.md", in: device.local), "eggs")
        XCTAssertEqual(contents(of: device.outside), [])
    }

    func testARootPickMakesAndFillsTheVaultUnderObsidian() async throws {
        let device = makeDevice()
        let database = InMemoryRecordDatabase()
        try await write("eggs", to: groceries, in: database, as: hub, at: t0)
        let memory = memory(database, on: device)
        await memory.sync()

        let moved = await memory.keepInICloudDrive(device.iCloudDriveRoot)
        XCTAssertNil(moved)

        let made = device.iCloudDriveRoot
            .appendingPathComponent("Obsidian/\(VaultHome.vaultName())", isDirectory: true)
        XCTAssertEqual(memory.home.folder, made)
        XCTAssertEqual(text("Groceries.md", in: made), "eggs")
        XCTAssertEqual(memory.homeSummary, "iCloud Drive › Obsidian › Topo")
        // The grant stays on what the person handed over, not on the folder made under it.
        XCTAssertEqual(memory.home.scope, device.iCloudDriveRoot)
        // The baseline travels with the files, and the old copy goes.
        XCTAssertNotNil(text(".topo/mirror.json", in: made))
        XCTAssertNil(contents(of: device.local))
    }

    // MARK: A home that cannot be reached

    /// A bookmark that will not resolve is a home nothing runs against — not a reason to fill this
    /// phone with a memory the person asked to keep somewhere else.
    func testALostBookmarkStopsEveryPass() async throws {
        let device = makeDevice()
        let database = InMemoryRecordDatabase()
        try await write("eggs", to: groceries, in: database, as: hub, at: t0)
        let bookmarks = InMemoryBookmarkStore(Data("not a bookmark".utf8))
        let memory = memory(database, on: device, bookmarks: bookmarks)

        await memory.sync()

        guard case .lost = memory.home else { return XCTFail("the home is \(memory.home)") }
        XCTAssertNil(memory.lastReport)
        XCTAssertNil(memory.lastSync)
        XCTAssertNil(contents(of: device.local))
        XCTAssertTrue(memory.summary.contains("lost"))
    }

    // MARK: The offer

    func testTheOfferStandsOnlyOnceAndOnlyWhileTheMemoryIsOnThisPhone() async throws {
        let device = makeDevice()
        let database = InMemoryRecordDatabase()
        for index in 0...Memory.offerThreshold {
            try await write("note", to: VaultPath("note-\(index).md")!, in: database, as: hub, at: t0)
        }
        let memory = memory(database, on: device)
        await memory.sync()

        XCTAssertEqual(memory.offer, .obsidian)

        let moved = await memory.keepInICloudDrive(device.obsidianVault)
        XCTAssertNil(moved)
        // Nothing to offer once the memory is already there.
        XCTAssertNil(memory.offer)
    }

    func testAVaultWithAHandfulInItIsNotOfferedAnything() async throws {
        let device = makeDevice()
        let database = InMemoryRecordDatabase()
        try await write("eggs", to: groceries, in: database, as: hub, at: t0)
        let memory = memory(database, on: device)
        await memory.sync()

        XCTAssertEqual(memory.lastReport?.files, 1)
        XCTAssertNil(memory.offer)
    }
}

/// A clock a test moves.
private final class HandClock: @unchecked Sendable {
    private let lock = NSLock()
    private var at: Date
    init(_ at: Date) { self.at = at }
    var now: Date {
        get { lock.withLock { at } }
        set { lock.withLock { at = newValue } }
    }
}

/// A call that waits until `release()`.
private actor Parked {
    private var waiter: CheckedContinuation<Void, Never>?
    var waiting: Bool { waiter != nil }
    func wait() async { await withCheckedContinuation { waiter = $0 } }
    func release() {
        waiter?.resume()
        waiter = nil
    }
}

/// Records how many passes the memory had begun each time the vault's place was saved.
private actor PlaceSaves: ForwardingDatabase {
    nonisolated let base: any RecordDatabase = InMemoryRecordDatabase()
    private var passes: (@MainActor @Sendable () -> Int)?
    private(set) var said: [Int] = []

    func watch(_ passes: @escaping @MainActor @Sendable () -> Int) { self.passes = passes }

    func save(_ records: [Record], through base: any RecordDatabase) async throws -> [Record] {
        if let passes, records.contains(where: { $0.id == RecordID("memory/home") }) { said.append(await passes()) }
        return try await base.save(records)
    }
}
