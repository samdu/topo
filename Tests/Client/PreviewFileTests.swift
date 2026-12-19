import Foundation
import XCTest

@testable import Topo

/// Review Focus 6 of docs/plans/preview-in-app.md: a preview's pictures are each a file of their
/// own under a name never used before, and the tool takes away its own pictures and nothing else.
@MainActor
final class PreviewFileTests: XCTestCase {
    private var home: URL!

    override func setUp() async throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("preview-files-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(PreviewFiles.folder), withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: home)
    }

    private var folder: URL { home.appendingPathComponent(PreviewFiles.folder) }
    private var names: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }
    private let moment = Date(timeIntervalSince1970: 1_793_580_360)

    private func age(_ name: String, days: Double) throws {
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-days * 86_400)],
                                              ofItemAtPath: folder.appendingPathComponent(name).path)
    }

    /// Mutant: a name of the second alone, or a taken name answered with the old path.
    func testTwoPreviewsInOneSecondAreTwoFiles() throws {
        let first = try PreviewFiles.write([("systemSmall", Data("one".utf8))], slot: "demo", at: moment, under: home)
        let second = try PreviewFiles.write([("systemSmall", Data("two".utf8))], slot: "demo", at: moment, under: home)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(names.count, 2)
        // A mark already taken is drawn again rather than answered with the file that has it.
        var marks = ["deadbeef", "deadbeef", "0badf00d"]
        let taken = try PreviewFiles.write([("systemSmall", Data("three".utf8))], slot: "demo", at: moment, under: home,
                                           mark: { marks.removeFirst() })
        let again = try PreviewFiles.write([("systemSmall", Data("four".utf8))], slot: "demo", at: moment, under: home,
                                           mark: { marks.removeFirst() })
        XCTAssertEqual(taken, ["\(PreviewFiles.guestHome)/previews/20261102T004600Z-demo-systemSmall-deadbeef.png"])
        XCTAssertEqual(again, ["\(PreviewFiles.guestHome)/previews/20261102T004600Z-demo-systemSmall-0badf00d.png"])
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("20261102T004600Z-demo-systemSmall-deadbeef.png")), Data("three".utf8))
        XCTAssertEqual(names.count, 4)
        for name in names { XCTAssertTrue(PreviewFiles.isOurs(name), name) }
    }

    /// Mutant: `HomeFile.clear` in the sweep's place, a pattern that takes any PNG, or a link
    /// followed.
    func testRemovesOnlyItsOwn() throws {
        let old = try PreviewFiles.write([("systemSmall", Data("old".utf8))], slot: "demo", at: moment, under: home)
        let fresh = try PreviewFiles.write([("systemMedium", Data("fresh".utf8))], slot: "demo", at: moment, under: home)
        let oldName = try XCTUnwrap(old.first?.split(separator: "/").last.map(String.init))
        try age(oldName, days: 8)
        // The guest's own: a picture of another name, ones named like a preview but of the wrong
        // shape (names apart in more than case, as the simulator's disk folds it), and a link named as a preview's to a file outside.
        // A name with the stamp's T and Z where they go and letters for its digits; a hidden
        // `.part` not of a write's shape.
        for name in ["notes.png", "20261102T004600Z-demo-systemSmall-DEADBEEF.png", "20261102T004600Z-Demo-systemSmall-0badf00d.png",
                     "holidaysTbeacheZ-demo-beach-0badf00d.png", ".notes.part"] {
            try Data("guest".utf8).write(to: folder.appendingPathComponent(name))
            try age(name, days: 8)
        }
        let outside = home.appendingPathComponent("outside.png")
        try Data("outside".utf8).write(to: outside)
        let link = "20261102T004600Z-demo-systemLarge-abcdef01.png"
        try FileManager.default.createSymbolicLink(atPath: folder.appendingPathComponent(link).path, withDestinationPath: outside.path)

        // A write's hidden file left behind by a kill, past a minute old.
        let part = ".\(UUID().uuidString).part"
        try Data("half".utf8).write(to: folder.appendingPathComponent(part))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -120)],
                                              ofItemAtPath: folder.appendingPathComponent(part).path)

        PreviewFiles.sweep(under: home)
        XCTAssertFalse(names.contains(oldName), "a picture past its time stayed")
        XCTAssertFalse(names.contains(part), "a write's hidden file left behind stayed")
        XCTAssertTrue(names.contains(try XCTUnwrap(fresh.first?.split(separator: "/").last.map(String.init))), "a picture inside its time went")
        PreviewFiles.forget(under: home)
        XCTAssertEqual(names, [".notes.part", "20261102T004600Z-Demo-systemSmall-0badf00d.png", "20261102T004600Z-demo-systemLarge-abcdef01.png",
                               "20261102T004600Z-demo-systemSmall-DEADBEEF.png", "holidaysTbeacheZ-demo-beach-0badf00d.png", "notes.png"])
        XCTAssertEqual(try Data(contentsOf: outside), Data("outside".utf8))
    }

    /// Mutant: nothing registered with the login's end.
    func testGoesWithTheLogin() throws {
        let login = LoginLife()
        let home = home!
        PreviewFiles.follow(login, home: { home })
        _ = try PreviewFiles.write([("systemSmall", Data("a".utf8)), ("accessoryInline", Data("b".utf8))], slot: "demo", at: moment, under: home)
        try Data("guest".utf8).write(to: folder.appendingPathComponent("mine.png"))
        XCTAssertEqual(names.count, 3)
        login.end()
        XCTAssertEqual(names, ["mine.png"])
    }
}
