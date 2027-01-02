import XCTest

@testable import TopoCore

final class MindMemoryTests: XCTestCase {
    private let vault = "/Users/a/Library/Application Support/Topo Hub/home/memory"

    func testTheThreeFilesAreImportedByAPathWithItsSpacesEscaped() throws {
        let text = try XCTUnwrap(MindMemory.told(in: "", vault: vault))
        XCTAssertEqual(text.split(separator: "\n").filter { $0.hasPrefix("@") }, ["MEMORY.md", "directives.md", "tail.md"].map {
            "@/Users/a/Library/Application\\ Support/Topo\\ Hub/home/memory/\($0)"
        })
        XCTAssertTrue(text.contains("`\(vault)`"))
    }

    /// Mutant: the block is appended at every launch.
    func testItIsWrittenOnceAndFollowsTheVault() throws {
        let first = try XCTUnwrap(MindMemory.told(in: "Mine.", vault: "/old"))
        XCTAssertTrue(first.hasPrefix("Mine.\n\n\(MindMemory.begin)\n"))
        XCTAssertNil(MindMemory.told(in: first, vault: "/old"))
        let moved = try XCTUnwrap(MindMemory.told(in: first + "More of mine.\n", vault: vault))
        XCTAssertEqual(moved, "Mine.\n\n\(MindMemory.block(vault: vault))\nMore of mine.\n")
    }

    /// Mutant: what is between a stray mark and the block goes with it.
    func testAMarkWithoutItsOtherHalfTakesNoWords() throws {
        let (begin, end) = (MindMemory.begin, MindMemory.end)
        for (before, after) in [("\(begin)\nkept\n", ""), ("\(end)\nkept\n", ""), ("", "\nkept\n\(end)\n"), ("", "\nkept\n\(begin)\n")] {
            let text = before + MindMemory.block(vault: "/old") + after
            XCTAssertEqual(MindMemory.told(in: text, vault: "/new"), before + MindMemory.block(vault: "/new") + after)
        }
        let lone = "\(begin)\nkept\n"
        let once = try XCTUnwrap(MindMemory.told(in: lone, vault: "/new"))
        XCTAssertEqual(once, lone + "\n" + MindMemory.block(vault: "/new") + "\n")
        XCTAssertNil(MindMemory.told(in: once, vault: "/new"))
    }
}
