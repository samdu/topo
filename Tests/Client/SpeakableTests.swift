import TopoTurn
import XCTest

@testable import Topo

/// A reply as the voice reads it (`Speakable.text(from:)`): each row is a source the transcript
/// draws and the words the voice is handed for it.
final class SpeakableTests: XCTestCase {
    private func check(_ rows: [(source: String, spoken: String)],
                       file: StaticString = #filePath, line: UInt = #line) {
        for row in rows {
            XCTAssertEqual(Speakable.text(from: row.source), row.spoken,
                           "source: \(row.source.debugDescription)", file: file, line: line)
        }
    }

    func testInlineCodeIsReadWithItsPunctuationSaid() {
        check([
            ("Should I read `look.json`?", "Should I read look dot json?"),
            ("`settings.json`", "settings dot json"),
            ("`~/.claude/settings.json`", "tilde slash dot claude slash settings dot json"),
            ("`/home/topo`", "slash home slash topo"),
            ("Run `PrePromptSubmit` first.", "Run PrePromptSubmit first."),
            ("`src/lib`", "src slash lib"),
            ("`x.c`", "x dot c"),
            ("Run `./look.json` now.", "Run dot slash look dot json now."),
            ("`CLAUDE.md`", "CLAUDE dot md"),
            ("`3.5`", "3 dot 5"),
            ("`Tests/Client/`", "Tests slash Client slash"),
            ("`/memory` or `and/or`", "slash memory or and slash or"),
            ("Fetch `https://example.com/?file=look.json` again.", "Fetch https://example.com/?file=look.json again."),
        ])
    }

    func testBareFileNamesAreReadWithTheirDotsSaid() {
        check([
            ("Edit look.json, serve.py and Look.swift.", "Edit look dot json, serve dot py and Look dot swift."),
            ("I wrote it to look.json.", "I wrote it to look dot json."),
            ("CLAUDE.md", "claude dot md"),
            ("See README.md first", "See readme dot md first"),
            ("API.md", "API dot md"),
            (".gitignore", "dot gitignore"),
            ("Apps/Client/Speaker.swift", "Apps slash Client slash Speaker dot swift"),
            ("Run a.py first.", "Run a dot py first."),
            ("`x.md`", "x dot md"),
        ])
    }

    func testPathsAreReadWithTheirSlashesSaid() {
        check([
            ("/memory", "slash memory"),
            ("/home/topo", "slash home slash topo"),
            ("Look in /home/topo.", "Look in slash home slash topo."),
            ("It is in ~/Desktop/", "It is in tilde slash Desktop"),
            ("Open Apps/Client.", "Open Apps slash Client."),
            ("Tests/Client/", "Tests slash Client"),
            ("In Packages/TopoCore now", "In Packages slash TopoCore now"),
            ("see src/my_module", "see src slash my_module"),
        ])
    }

    /// What reads as it is written: full stops, decimals, versions, abbreviations, addresses.
    func testWhatIsNotAFileNameIsLeftAlone() {
        check([
            ("It ends here. Next sentence.", "It ends here. Next sentence."),
            ("Version 3.5 is out.", "Version 3.5 is out."),
            ("Pinned at v1.2.3 today.", "Pinned at v1.2.3 today."),
            ("Bring snacks, e.g. crisps, i.e. food.", "Bring snacks, e.g. crisps, i.e. food."),
            ("Wait... what?", "Wait... what?"),
            ("Tea and/or coffee.", "Tea and/or coffee."),
            ("Ask him/her.", "Ask him/her."),
            ("Yes/no?", "Yes/no?"),
            ("An A/B test.", "An A/B test."),
            ("Over TCP/IP.", "Over TCP/IP."),
            ("Add 1/2 a cup.", "Add 1/2 a cup."),
            ("On 9/26/2026.", "On 9/26/2026."),
            ("At 9 a.m. today.", "At 9 a.m. today."),
            ("Mail sam@example.com today.", "Mail sam@example.com today."),
            ("See ftp://example.com/a.json now.", "See ftp://example.com/a.json now."),
            ("Mail look.json@example.com, then look.json.", "Mail look.json@example.com, then look dot json."),
            ("PrePromptSubmit", "PrePromptSubmit"),
            ("line one\nline two", "line one\nline two"),
        ])
    }

    /// A link is read as its words; a bare URL, whose words are its address, as its host.
    func testALinkIsItsWordsAndABareURLItsHost() {
        check([
            ("Read [the docs](https://example.com/docs.html).", "Read the docs."),
            ("Read [look.json](https://example.com/look.json).", "Read look dot json."),
            ("See https://example.com/a.json now.", "See a link to example dot com now."),
            ("See https://example.com/?file=look.json&path=/home/topo now.", "See a link to example dot com now."),
            ("Open <https://docs.example.co.uk/look.json>.", "Open a link to docs dot example dot co dot uk."),
            ("Go to www.example.com/look.json today.", "Go to a link to example dot com today."),
            ("It is at https://example.com.", "It is at a link to example dot com."),
            ("[https://example.com/a](https://example.com/a)", "a link to example dot com"),
            // A link a tap does not follow is words, and an address in words is left as written.
            ("See [the file](file:///etc/hosts) now.", "See the file now."),
        ])
    }

    func testMarkupIsDroppedNotSpoken() {
        check([
            ("**bold** and _em_", "bold and em"),
            ("# Heading", "Heading"),
            ("## Two\nwords", "Two\nwords"),
            ("- one\n- two", "one\ntwo"),
            ("1. first\n2. second", "first\nsecond"),
            ("Read [the docs](https://example.com/docs.html).", "Read the docs."),
            ("> quoted look.json", "quoted look dot json"),
            ("one\n\n---\n\ntwo", "one\ntwo"),
        ])
    }

    /// A code block is its number in the reply, the caption the transcript draws over it, and
    /// never its language or its code.
    func testACodeBlockIsReferredToByItsNumber() {
        check([
            ("```swift\nlet x = look.json\n```", "See code block 1."),
            ("```\nplain\n```", "See code block 1."),
            ("Here:\n\n```sh\nls /tmp\n```\n\nDone.", "Here:\nSee code block 1.\nDone."),
            ("First:\n\n```swift\na\n```\n\nthen:\n\n```\nb\n```\n\n- and\n\n  ```py\n  c\n  ```",
             "First:\nSee code block 1.\nthen:\nSee code block 2.\nand\nSee code block 3."),
            ("> ```\n> quoted\n> ```\n\n```\nafter\n```", "See code block 1.\nSee code block 2."),
        ])
    }

    /// Pounds with pence are said as pounds and pence, since Phonon says the pence of `£4.50` as
    /// cents; whole pounds and other currencies are left as written.
    func testPoundsAndPenceAreSaidAsPence() {
        check([
            ("It costs £4.50.", "It costs 4 pounds and 50 pence."),
            ("It costs £0.99.", "It costs 99 pence."),
            ("It costs £1.05.", "It costs 1 pound and 5 pence."),
            ("It costs £0.01.", "It costs 1 penny."),
            ("It costs £1,234.56 in total.", "It costs 1,234 pounds and 56 pence in total."),
            ("Tea is £2.40 and cake is £3.15.", "Tea is 2 pounds and 40 pence and cake is 3 pounds and 15 pence."),
            ("It costs £4.", "It costs £4."),
            ("It costs £1,250.00.", "It costs £1,250.00."),
            ("It costs $4.50 or €3.20.", "It costs $4.50 or €3.20."),
            ("Not a price: £4.505.", "Not a price: £4.505."),
            ("It raised £1.25bn.", "It raised £1.25bn."),
        ])
    }

    /// The spoken-turn line tells the mind what the listener hears in a block's place, so its
    /// words are the voice's own: "See code block N" with N the block's number from 1 in the
    /// order the reply writes them, which is the caption's, and "A table with N rows".
    func testTheSpokenLineSaysWhatTheVoiceSaysForABlock() {
        let reply = "One:\n\n```\na\n```\n\n| a |\n|---|\n| 1 |\n| 2 |\n\nTwo:\n\n```\nb\n```"
        let lines = Speakable.lines(from: reply)
        XCTAssertEqual(lines.compactMap(\.codeBlock), [1, 2])
        XCTAssertEqual(Markdown.blocks(reply).compactMap(\.codeNumber), [1, 2], "the captions the transcript draws")
        let block = lines.first { $0.codeBlock == 2 }?.text
        XCTAssertEqual(block, "See code block 2.")
        let table = lines.first { $0.text.hasPrefix("A table") }?.text
        XCTAssertEqual(table, "A table with 2 rows.")
        for said in [block, table].compactMap({ $0 }) {
            let named = String(said.dropLast()).replacingOccurrences(of: "2", with: "N")
            XCTAssertTrue(SpokenTurn.line.contains("\"" + named + "\""), "the line does not say \(named)")
        }
        XCTAssertTrue(SpokenTurn.line.contains("numbered from 1 in the order written in this reply"))
        // A reply's later message, after a tool call, is more of the same text after a paragraph
        // break as the voice reads it, so its block is numbered on from the first message's, as
        // the transcript's caption is (`codeBefore`).
        let later = Speaker.spoken("First:\n\n```\na\n```" + "\n\n" + "Then:\n\n```\nb\n```")
        XCTAssertEqual(later.compactMap(\.block), [1, 2])
        XCTAssertEqual(later.last?.text, "See code block 2.")
    }

    /// Which line stands for which block is carried with the line, not read back from its words:
    /// prose saying "See code block 1." stands for no block, and each block's own line for its own.
    func testOnlyABlocksOwnLineStandsForIt() {
        let lines = Speakable.lines(from: "See code block 1.\n\n```\na\n```\n\nSee code block 3.\n\n```\nb\n```")
        XCTAssertEqual(lines, [
            Speakable.Line(text: "See code block 1.", codeBlock: nil),
            Speakable.Line(text: "See code block 1.", codeBlock: 1),
            Speakable.Line(text: "See code block 3.", codeBlock: nil),
            Speakable.Line(text: "See code block 2.", codeBlock: 2),
        ])
    }

    func testATableIsCountedNotRead() {
        check([
            ("| a | b |\n|---|---|\n| 1 | 2 |\n| 3 | 4 |", "A table with 2 rows."),
            ("| file |\n|---|\n| look.json |", "A table with 1 row."),
            ("Sizes:\n\n| a |\n|---|\n| 1 |\n\n| b |\n|---|\n| 2 |\n| 3 |\n\nThat is all.",
             "Sizes:\nA table with 1 row.\nA table with 2 rows.\nThat is all."),
        ])
    }
}
