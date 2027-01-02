import CryptoKit
import Foundation
import XCTest

@testable import TopoCore

/// Carrying the vault's files from one folder to another: what arrives, what is left alone, and
/// what happens to a file already standing where one of them goes. Every test here runs over two
/// temporary directories; the coordination, the security scope and the commit are the caller's and
/// are not exercised here.
final class VaultTransferTests: XCTestCase {
    private let device = DeviceID("phone")
    private let now = Date(timeIntervalSince1970: 1_756_000_000)

    private func makeFolder(_ name: String) -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("topo-transfer-\(name)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func write(_ text: String, to relative: String, in root: URL) {
        let file = relative.split(separator: "/").reduce(root) { $0.appendingPathComponent(String($1)) }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: file)
    }

    private func read(_ relative: String, in root: URL) -> String? {
        let file = relative.split(separator: "/").reduce(root) { $0.appendingPathComponent(String($1)) }
        guard let data = try? Data(contentsOf: file) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func names(in root: URL) -> [String] {
        let entries = VaultTransfer.entries(in: root)
        return (entries.files + entries.skipped).sorted()
    }

    // MARK: What arrives

    func testEveryFileAndTheBaselineArrive() throws {
        let source = makeFolder("source")
        let destination = makeFolder("destination")
        write("# Today", to: "notes/today.md", in: source)
        write("# Groceries", to: "Groceries.md", in: source)
        write("{\"version\":1}", to: ".topo/mirror.json", in: source)

        let outcome = try VaultTransfer.copy(from: source, to: destination, device: device, at: now)

        XCTAssertEqual(outcome.copied, ["Groceries.md", "notes/today.md"])
        XCTAssertTrue(outcome.baseline)
        XCTAssertEqual(read("notes/today.md", in: destination), "# Today")
        XCTAssertEqual(read("Groceries.md", in: destination), "# Groceries")
        XCTAssertEqual(read(".topo/mirror.json", in: destination), "{\"version\":1}")
        // Nothing is taken off the source: the removal is the caller's, after the commit.
        XCTAssertEqual(names(in: source), [".topo/mirror.json", "Groceries.md", "notes/today.md"])
    }

    /// A baseline naming these files as `texts` has them.
    private func baseline(_ texts: [String: String]) throws -> String {
        let digests = texts.mapValues { SHA256.hash(data: Data($0.utf8)).map { String(format: "%02x", $0) }.joined() }
        let json = try JSONSerialization.data(withJSONObject: ["version": 1, "files": digests, "heads": [String: [String]]()], options: .sortedKeys)
        return String(decoding: json, as: UTF8.self)
    }

    /// What a joining device has of a Thing the folder has deleted stays behind, its picture, transcript
    /// and save too, which would be there with no Thing to show them. One with a page the folder never
    /// had comes whole. Mutant: no look at what the folder has deleted.
    func testAThingTheFolderDeletedIsNotBroughtBackInPieces() throws {
        let source = makeFolder("source"), destination = makeFolder("destination")
        for slug in ["packing", "tides"] {
            write("<p>\(slug)", to: "things/\(slug)/index.html", in: source)
            write("[1]", to: "things/\(slug)/data.json", in: source)
            write("png", to: "things/\(slug)/photo.png", in: source)
            write("{}", to: "things/\(slug)/.agents/agent-a1.jsonl", in: source)
            write(ThingDeletion.text, to: "things/\(slug).deleted.json", in: destination)
        }
        write(try baseline(["things/packing/index.html": "<p>packing", "things/tides/index.html": "<p>older"]), to: ".topo/mirror.json", in: destination)

        let outcome = try VaultTransfer.copy(from: source, to: destination, device: device, at: now)

        let its = ["data.json", "index.html", "photo.png"]
        XCTAssertEqual(names(in: destination).filter { $0.hasPrefix("things/") }.sorted(),
                       (["things/packing.deleted.json", "things/tides.deleted.json", "things/tides/.agents/agent-a1.jsonl"] + its.map { "things/tides/\($0)" }).sorted())
        XCTAssertEqual(outcome.known.filter { $0.hasPrefix("things/") }, (["things/packing/.agents/agent-a1.jsonl"] + its.map { "things/packing/\($0)" }).sorted())
    }

    /// A second device's copy joins the folder the first has worked in since: what the folder had
    /// and has changed or deleted is left behind, and what it never had arrives.
    func testAMemoryJoiningAnotherBringsOnlyWhatThatOneNeverHad() throws {
        for level in [false, true] {
            let (mine, shared) = (makeFolder("mine"), makeFolder("shared"))
            let before = ["same.md": "same", "edited.md": "old", "deleted.md": "gone", "both.md": "old", "mine.md": "old", "dropped.md": "old", "dropped-edited.md": "old"]
            for (name, text) in before where !name.hasPrefix("dropped") { write(text, to: name, in: mine) }
            write("mine", to: "both.md", in: mine)
            write("mine", to: "mine.md", in: mine)
            write("new here", to: "new.md", in: mine)
            let own = try baseline(["same.md": "same"]), its = try baseline(before)
            write(own, to: ".topo/mirror.json", in: mine)
            for (name, text) in ["same.md": "same", "edited.md": "newer", "both.md": "theirs", "mine.md": "old", "dropped.md": "old", "dropped-edited.md": "newer", ".topo/mirror.json": its] { write(text, to: name, in: shared) }

            let outcome = try VaultTransfer.copy(from: mine, to: shared, device: device, at: now, level: level)

            XCTAssertEqual(outcome.known, (level ? [] : [".topo/mirror.json"]) + ["deleted.md", "edited.md"])
            XCTAssertEqual(read("edited.md", in: shared), "newer")
            XCTAssertNil(read("deleted.md", in: shared), "a file deleted in the folder came back")
            XCTAssertEqual(read("new.md", in: shared), "new here")
            // Deleted on a device level with the store, and only where nobody has edited it since.
            XCTAssertEqual(read("dropped.md", in: shared) == nil, level)
            XCTAssertEqual(outcome.removed, level ? ["dropped.md"] : [])
            XCTAssertEqual(read("dropped-edited.md", in: shared), "newer")
            XCTAssertEqual(read("both.md", in: shared), "theirs")
            XCTAssertEqual(read(try XCTUnwrap(outcome.conflicted["both.md"]), in: shared), "mine")
            // Only a copy level with the store is known to be the newer of the two.
            XCTAssertEqual(read("mine.md", in: shared), level ? "mine" : "old")
            XCTAssertEqual(outcome.conflicted["mine.md"] == nil, level)
            XCTAssertEqual(read(".topo/mirror.json", in: shared), level ? own : its)
        }
    }

    /// A copy cut short leaves no baseline, so the next one takes no file it had not come to for one the
    /// folder has since deleted.
    func testACopyCutShortSaysNothingOfTheFilesItDidNotReach() throws {
        let (source, destination) = (makeFolder("source"), makeFolder("destination"))
        for name in ["a.md", "b.md"] { write("old", to: name, in: source) }
        write(try baseline(["a.md": "old", "b.md": "old"]), to: ".topo/mirror.json", in: source)
        write("in the way", to: "b.md/x.md", in: destination)
        XCTAssertThrowsError(try VaultTransfer.copy(from: source, to: destination, device: device, at: now))
        XCTAssertEqual(read("a.md", in: destination), "old")
        XCTAssertNil(read(".topo/mirror.json", in: destination))
        try FileManager.default.removeItem(at: destination.appendingPathComponent("b.md"))
        let outcome = try VaultTransfer.copy(from: source, to: destination, device: device, at: now)
        XCTAssertEqual(outcome.known, [])
        XCTAssertEqual(read("b.md", in: destination), "old")
        XCTAssertTrue(outcome.baseline)
    }

    /// A file iCloud has not brought here says nothing of what it holds, and is not written over.
    func testAFileThatHasNotArrivedStopsTheTransfer() throws {
        let (source, destination) = (makeFolder("source"), makeFolder("destination"))
        write("mine", to: "notes/today.md", in: source)
        write("", to: "notes/.today.md.icloud", in: destination)
        XCTAssertThrowsError(try VaultTransfer.copy(from: source, to: destination, device: device, at: now)) {
            XCTAssertEqual($0 as? VaultTransfer.Failure, .notArrived("notes/today.md"))
        }
        XCTAssertNil(read("notes/today.md", in: destination))
    }

    func testASourceWithNoBaselineCarriesNone() throws {
        let source = makeFolder("source")
        let destination = makeFolder("destination")
        write("# Today", to: "notes/today.md", in: source)

        let outcome = try VaultTransfer.copy(from: source, to: destination, device: device, at: now)

        XCTAssertFalse(outcome.baseline)
        XCTAssertNil(read(".topo/mirror.json", in: destination))
    }

    // MARK: What the destination already holds

    func testAFileAlreadyThereWithOtherTextKeepsItsNameAndTheCarriedOneLandsBeside() throws {
        let source = makeFolder("source")
        let destination = makeFolder("destination")
        write("what the phone had", to: "Groceries.md", in: source)
        write("what Obsidian had", to: "Groceries.md", in: destination)

        let outcome = try VaultTransfer.copy(from: source, to: destination, device: device, at: now)

        XCTAssertEqual(read("Groceries.md", in: destination), "what Obsidian had")
        let copy = try XCTUnwrap(outcome.conflicted["Groceries.md"])
        XCTAssertEqual(copy, "Groceries (Conflicted copy phone 202508240146).md")
        XCTAssertEqual(read(copy, in: destination), "what the phone had")
        XCTAssertFalse(outcome.copied.contains("Groceries.md"))
    }

    func testAFileAlreadyThereWithTheSameTextIsNothingToDo() throws {
        let source = makeFolder("source")
        let destination = makeFolder("destination")
        write("the same", to: "Groceries.md", in: source)
        write("the same", to: "Groceries.md", in: destination)

        let outcome = try VaultTransfer.copy(from: source, to: destination, device: device, at: now)

        XCTAssertEqual(outcome.identical, ["Groceries.md"])
        XCTAssertTrue(outcome.conflicted.isEmpty)
        XCTAssertEqual(names(in: destination), ["Groceries.md"])
    }

    func testASecondConflictDoesNotTakeTheFirstOnesName() throws {
        let source = makeFolder("source")
        let destination = makeFolder("destination")
        write("what the phone had", to: "Groceries.md", in: source)
        write("what Obsidian had", to: "Groceries.md", in: destination)
        // A copy of that name is already in the destination, so the carried file needs another.
        write("an older copy", to: "Groceries (Conflicted copy phone 202508240146).md", in: destination)

        let outcome = try VaultTransfer.copy(from: source, to: destination, device: device, at: now)

        let copy = try XCTUnwrap(outcome.conflicted["Groceries.md"])
        XCTAssertEqual(copy, "Groceries (Conflicted copy phone 202508240146 2).md")
        XCTAssertEqual(read("Groceries (Conflicted copy phone 202508240146).md", in: destination),
                       "an older copy")
        XCTAssertEqual(read(copy, in: destination), "what the phone had")
    }

    func testTheDestinationsOwnHiddenFoldersAreLeftAlone() throws {
        let source = makeFolder("source")
        let destination = makeFolder("destination")
        write("# Today", to: "notes/today.md", in: source)
        write("{\"theme\":\"obsidian\"}", to: ".obsidian/appearance.json", in: destination)

        _ = try VaultTransfer.copy(from: source, to: destination, device: device, at: now)

        XCTAssertEqual(read(".obsidian/appearance.json", in: destination), "{\"theme\":\"obsidian\"}")
    }

    func testObsidiansOwnFolderIsNotCarried() throws {
        let source = makeFolder("source")
        let destination = makeFolder("destination")
        write("# Today", to: "notes/today.md", in: source)
        write("{\"theme\":\"moonstone\"}", to: ".obsidian/appearance.json", in: source)

        let outcome = try VaultTransfer.copy(from: source, to: destination, device: device, at: now)

        XCTAssertNil(read(".obsidian/appearance.json", in: destination))
        XCTAssertEqual(outcome.copied, ["notes/today.md"])
    }

    // MARK: What is not a file

    func testASymbolicLinkIsSkippedRatherThanFollowed() throws {
        let source = makeFolder("source")
        let destination = makeFolder("destination")
        let outside = makeFolder("outside")
        write("not the person's memory", to: "secret.md", in: outside)
        write("# Today", to: "notes/today.md", in: source)
        try FileManager.default.createSymbolicLink(at: source.appendingPathComponent("link.md"),
                                                   withDestinationURL: outside.appendingPathComponent("secret.md"))

        let outcome = try VaultTransfer.copy(from: source, to: destination, device: device, at: now)

        XCTAssertEqual(outcome.copied, ["notes/today.md"])
        XCTAssertTrue(outcome.skipped.contains("link.md"))
        XCTAssertNil(read("link.md", in: destination))
    }

    /// A folder is a way down to files, never a file to carry: a walk that took every entry would
    /// try to read one as bytes and call the move failed.
    func testAFolderIsNotCarriedAsAFile() {
        let source = makeFolder("source")
        write("# Today", to: "notes/today.md", in: source)
        let found = VaultTransfer.entries(in: source)
        XCTAssertEqual(found.files, ["notes/today.md"])
        XCTAssertFalse(found.files.contains("notes"))
        XCTAssertFalse(found.skipped.contains("notes"))
    }

    func testAPathAVaultCannotHoldIsSkipped() throws {
        let source = makeFolder("source")
        let destination = makeFolder("destination")
        write("# Today", to: "notes/today.md", in: source)
        write("mine", to: ".topo/something-else.md", in: source)

        let outcome = try VaultTransfer.copy(from: source, to: destination, device: device, at: now)

        XCTAssertEqual(outcome.copied, ["notes/today.md"])
        XCTAssertTrue(outcome.skipped.contains(".topo/something-else.md"))
        XCTAssertNil(read(".topo/something-else.md", in: destination))
    }

    // MARK: When it stops

    func testADestinationThatCannotBeWrittenStopsTheTransferAndLeavesTheSource() throws {
        let source = makeFolder("source")
        let destination = makeFolder("destination")
        write("# Today", to: "notes/today.md", in: source)
        // A folder standing where the file's folder goes, with nothing writable in it.
        try FileManager.default.createDirectory(at: destination.appendingPathComponent("notes"),
                                                withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500],
                                              ofItemAtPath: destination.appendingPathComponent("notes").path)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700],
                                                   ofItemAtPath: destination.appendingPathComponent("notes").path)
        }

        XCTAssertThrowsError(try VaultTransfer.copy(from: source, to: destination,
                                                    device: device, at: now)) { error in
            XCTAssertEqual(error as? VaultTransfer.Failure, .unwritable("notes/today.md"))
        }
        XCTAssertEqual(read("notes/today.md", in: source), "# Today")
    }

    /// A name that is a file in the memory and a folder in the new home. Neither is wrong —
    /// `MemoryVault` keeps both, since two devices can write `notes` and `notes/today.md` without
    /// either being mistaken — but on one disk only one of them can stand at that name, and
    /// nothing the transfer could write would leave both. So the move stops before the commit,
    /// with the memory where it was and the name it hit said.
    func testAFolderInTheNewHomeWhereTheMemoryHasAFileStopsTheMove() throws {
        let source = makeFolder("source")
        let destination = makeFolder("destination")
        write("everything I know", to: "notes", in: source)
        write("# Today", to: "notes/today.md", in: destination)

        XCTAssertThrowsError(try VaultTransfer.copy(from: source, to: destination,
                                                    device: device, at: now)) { error in
            XCTAssertEqual(error as? VaultTransfer.Failure,
                           .obstructed("notes", .folderInTheNewHome))
        }
        XCTAssertEqual(read("notes", in: source), "everything I know")
        XCTAssertEqual(read("notes/today.md", in: destination), "# Today")
    }

    /// The same collision the other way: the memory keeps a folder at a name the new home holds a
    /// file at.
    func testAFileInTheNewHomeWhereTheMemoryHasAFolderStopsTheMove() throws {
        let source = makeFolder("source")
        let destination = makeFolder("destination")
        write("# Today", to: "notes/today.md", in: source)
        write("their own notes", to: "notes", in: destination)

        XCTAssertThrowsError(try VaultTransfer.copy(from: source, to: destination,
                                                    device: device, at: now)) { error in
            XCTAssertEqual(error as? VaultTransfer.Failure,
                           .obstructed("notes", .fileInTheNewHome))
        }
        XCTAssertEqual(read("notes/today.md", in: source), "# Today")
        XCTAssertEqual(read("notes", in: destination), "their own notes")
    }
}

/// Running a transfer again after one that stopped before the commit. The move's promise is that
/// the next attempt writes over what the last one wrote, file by file, and a conflict copy is a
/// file like any other: one already standing there with these very bytes is this transfer's own
/// work, not a second file to make room for.
final class VaultTransferRetryTests: XCTestCase {
    private let device = DeviceID("phone")
    private let now = Date(timeIntervalSince1970: 1_756_000_000)

    private func makeFolder(_ name: String) -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("topo-retry-\(name)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func write(_ text: String, to relative: String, in root: URL) {
        let file = relative.split(separator: "/").reduce(root) { $0.appendingPathComponent(String($1)) }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: file)
    }

    private func read(_ relative: String, in root: URL) -> String? {
        let file = relative.split(separator: "/").reduce(root) { $0.appendingPathComponent(String($1)) }
        guard let data = try? Data(contentsOf: file) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func testARetryAfterAPartialConflictedTransferLeavesOneCopy() throws {
        let source = makeFolder("source")
        let destination = makeFolder("destination")
        write("what the phone had", to: "A.md", in: source)
        write("# Today", to: "notes/B.md", in: source)
        write("what Obsidian had", to: "A.md", in: destination)
        // The first attempt writes A's conflict copy and then cannot write B.
        let shut = destination.appendingPathComponent("notes", isDirectory: true)
        try FileManager.default.createDirectory(at: shut, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: shut.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: shut.path)
        }
        XCTAssertThrowsError(try VaultTransfer.copy(from: source, to: destination,
                                                    device: device, at: now))
        let copy = "A (Conflicted copy phone 202508240146).md"
        XCTAssertEqual(read(copy, in: destination), "what the phone had")

        // The way is clear; the whole thing runs again.
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: shut.path)
        let outcome = try VaultTransfer.copy(from: source, to: destination, device: device, at: now)

        XCTAssertEqual(outcome.conflicted["A.md"], copy)
        XCTAssertEqual(read(copy, in: destination), "what the phone had")
        XCTAssertEqual(read("A.md", in: destination), "what Obsidian had")
        XCTAssertEqual(read("notes/B.md", in: destination), "# Today")
        // One copy of A, not one per attempt.
        let names = VaultTransfer.entries(in: destination).files.sorted()
        XCTAssertEqual(names, ["A (Conflicted copy phone 202508240146).md", "A.md", "notes/B.md"])
    }
}
