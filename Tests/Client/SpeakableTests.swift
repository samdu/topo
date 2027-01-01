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

    /// An amount with a minor part is said as a price is: the major unit, then the minor amount
    /// in words with no unit, since Phonon names the minor unit itself and calls pence cents. The
    /// minor unit is said only when there is no major amount. Whole amounts, and anything that is
    /// not an amount, are left as written.
    func testAnAmountIsSaidAsAPrice() {
        check([
            ("It costs $4.50.", "It costs 4 dollars fifty."),
            ("It costs £4.50.", "It costs 4 pounds fifty."),
            ("It costs €4.50.", "It costs 4 euros fifty."),
            ("It costs $4.00.", "It costs 4 dollars."),
            ("It costs $4.05.", "It costs 4 dollars oh five."),
            ("It costs $0.50.", "It costs 50 cents."),
            ("It costs £0.01.", "It costs 1 penny."),
            ("It costs £1.20.", "It costs 1 pound twenty."),
            ("It costs $1,234.56.", "It costs 1,234 dollars fifty-six."),
            ("Tea is £2.40 and cake is £3.15.", "Tea is 2 pounds forty and cake is 3 pounds fifteen."),
            ("It costs £4.", "It costs £4."),
            ("It costs $12500.", "It costs $12500."),
            ("Not a price: £4.505.", "Not a price: £4.505."),
            ("It raised £1.25bn.", "It raised £1.25bn."),
            ("It costs US$4.50.", "It costs US$4.50."),
            ("It costs $4.50-$5.00.", "It costs $4.50-$5.00."),
            ("It costs $4.50–$5.00.", "It costs $4.50–$5.00."),
            ("It costs $4.50—$5.00.", "It costs $4.50—$5.00."),
            ("It costs $4.50 to $5.00.", "It costs 4 dollars fifty to 5 dollars."),
        ])
    }

    /// A phone number, as the platform's detector finds one, is said a digit at a time in words,
    /// each group as written followed by a pause and a leading `+` as "plus". What the detector
    /// does not take for a phone number is left to the rules after it.
    func testAPhoneNumberIsSaidDigitByDigitInItsGroups() {
        check([
            ("Call 415-555-0123.", "Call four one five, five five five, zero one two three."),
            ("Call (415) 555-0123.", "Call four one five, five five five, zero one two three."),
            ("Call 4155550123.", "Call four one five five five five zero one two three."),
            ("Call +1 415 555 0123.", "Call plus one, four one five, five five five, zero one two three."),
            ("Call +1-415-555-0123.", "Call plus one, four one five, five five five, zero one two three."),
            ("Call 020 7946 0958.", "Call zero two zero, seven nine four six, zero nine five eight."),
            ("Call 07700 900123.", "Call zero seven seven zero zero, nine zero zero one two three."),
            ("Call +44 20 7946 0958.", "Call plus four four, two zero, seven nine four six, zero nine five eight."),
            // Two groups and a hyphen are a range as often as a local number: Phonon reads either.
            ("Call 555-0132.", "Call 555-0132."),
            ("It takes 300-1200 ms.", "It takes 300-1200 ms."),
            ("Pages 150-2000.", "Pages 150-2000."),
            ("Rooms 101-1250.", "Rooms 101-1250."),
            ("It costs $500-1000.", "It costs $500-1000."),
            ("From 1990-2005.", "From 1990-2005."),
            // Only the number a match opens with is said digit by digit; an extension the detector
            // takes with it is left as written, and a number that runs into letters or another
            // script's digits is left whole.
            ("Call 1-800-MY-APPLE today.", "Call 1-800-MY-APPLE today."),
            ("Call 555-123-4567 ext. 89 please.", "Call five five five, one two three, four five six seven ext. 89 please."),
            ("Call 555-123-4567 extension 89.", "Call five five five, one two three, four five six seven extension 89."),
            // A run with no groups is a code's to judge: a count of bytes is not one.
            ("It is 4294967296 bytes.", "It is 4,294,967,296 bytes."),
            ("Call ١٢٣-٤٥٦-٧٨٩٠ now.", "Call ١٢٣-٤٥٦-٧٨٩٠ now."),
            ("Build 4721 is out.", "Build 4721 is out."),
            ("See PR 978.", "See PR 978."),
            ("Version 26.1.2.", "Version 26.1.2."),
            ("It is due on 15/12/2026.", "It is due on 15/12/2026."),
            ("It is due on 2026-12-15.", "It is due on 2026-12-15."),
            ("Meet at 10:30.", "Meet at 10:30."),
            ("About 1,234,567 people.", "About 1,234,567 people."),
            ("It was built in 1987.", "It was built in 1987."),
            ("Add 23 eggs.", "Add 23 eggs."),
            ("The PIN is 0472.", "The PIN is 0472."),
        ])
    }

    /// A bare run of five digits or more is a code, said a digit at a time in words, since Phonon
    /// reads one of five or six as a quantity. One that is part of something else is left as written: a quantity
    /// with its commas, a decimal, a name, an address, a path or a date, and an amount, a measure or a
    /// percentage of up to six digits; and so are four digits or fewer. A measure, or an amount
    /// with cents, any longer is given its commas, and a range that long is said with "to".
    func testABareRunOfFiveDigitsIsACode() {
        check([
            ("Your code is 482913.", "Your code is four eight two nine one three."),
            ("Codes 48291, 77310 and 10293.", "Codes four eight two nine one, seven seven three one zero and one zero two nine three."),
            ("The serial is 31415926!", "The serial is three one four one five nine two six!"),
            ("Code: 12345.", "Code: one two three four five."),
            // Ten digits read alike whether the detector takes them for a phone number or not.
            ("Your code is 4829137201.", "Your code is four eight two nine one three seven two zero one."),
            ("Tracking 9400111899223197428490.", "Tracking nine four zero zero one one one eight nine nine two two three one nine seven four two eight four nine zero."),
            ("(12345)", "(one two three four five)"),
            ("About 482,913 people.", "About 482,913 people."),
            ("It costs $12500.", "It costs $12500."),
            ("It costs £12500.50.", "It costs 12500 pounds fifty."),
            ("It is 12345 dollars.", "It is 12345 dollars."),
            ("Pi is 3.14159.", "Pi is 3.14159."),
            ("It is 31415.9 metres.", "It is 31415.9 metres."),
            ("Version 12345.6.", "Version 12345.6."),
            ("It is 12500 km away.", "It is 12500 km away."),
            ("It is 12500km away.", "It is 12500km away."),
            ("It is 12500 mAh.", "It is 12500 mAh."),
            ("It weighs 12500 g.", "It weighs 12500 g."),
            ("It reached 40000°.", "It reached 40000°."),
            ("Up 12345%.", "Up 12345%."),
            ("Up 12345 %.", "Up 12345 %."),
            ("Mail a12345@example.com.", "Mail a12345@example.com."),
            ("See https://example.com/order?id=123456 now.", "See a link to example dot com now."),
            ("Open https://example.com/a?x=1&id=123456 now.", "Open a link to example dot com now."),
            ("See example.com/order?id=123456.", "See example.com/order?id=123456."),
            ("Go to example.com/12345/b.", "Go to example.com/12345/b."),
            ("Open it at ?id=123456&page=12345.", "Open it at ?id=123456&page=12345."),
            ("Open build/12345.log.", "Open build slash 12345 dot log."),
            ("Open 12345.log.", "Open 12345 dot log."),
            ("Ticket ABC-12345.", "Ticket ABC-12345."),
            ("Ticket #12345.", "Ticket #12345."),
            ("Order 12345-678.", "Order 12345-678."),
            ("Rows 10000–20000.", "Rows 10000 to 20000."),
            ("Take 12000–15000 steps.", "Take 12000 to 15000 steps."),
            ("About 9000–12000 people.", "About 9000 to 12000 people."),
            ("It has 1234567–2345678 rows.", "It has 1,234,567 to 2,345,678 rows."),
            ("About 12,000–15,000 people.", "About 12,000–15,000 people."),
            ("Take 5–10 minutes.", "Take 5–10 minutes."),
            ("It was 1990–2005.", "It was 1990–2005."),
            ("Order 12345–678–9.", "Order 12345–678–9."),
            ("Order 12345–678.", "Order 12345 to 678."),
            ("Ports 0–65535 are valid.", "Ports 0 to 65535 are valid."),
            ("Go from 15000–12000 feet.", "Go from 15000 to 12000 feet."),
            ("Down 12000–0 steps.", "Down 12000 to 0 steps."),
            ("Count 1234567–0.", "Count 1,234,567 to 0."),
            ("Take 12000–0.5.", "Take 12000–0.5."),
            ("Serial 12345–007.", "Serial 12345–007."),
            ("Runs 12000–15000km.", "Runs 12000–15000km."),
            ("Serial 0012345–0012400.", "Serial 0012345–0012400."),
            ("It costs $12345678.50.", "It costs 12,345,678 dollars fifty."),
            ("It is 1987.", "It is 1987."),
            ("Run `echo 12345`.", "Run echo one two three four five."),
            ("At `25000` feet.", "At two five zero zero zero feet."),
            ("Open `IMG_12345.jpg`.", "Open IMG_12345 dot jpg."),
            ("At 25000 feet, for 86400 seconds.", "At 25000 feet, for 86400 seconds."),
            // However much space stands between a quantity and its unit (`words` collapses it after).
            ("At 25000  feet.", "At 25000 feet."),
            ("About 873000\t people.", "About 873000\t people."),
            ("Up 12345  %.", "Up 12345 %."),
            ("About 873000 people and 1000000 users.", "About 873000 people and 1,000,000 users."),
            // A measure of seven digits or more gets its commas, since Phonon spells a run that long
            // out; one of six or fewer, an amount, and one that opens with a zero do not.
            ("It has 1234567 views.", "It has 1,234,567 views."),
            ("It is 12345678 bytes and 123456789 rows.", "It is 12,345,678 bytes and 123,456,789 rows."),
            ("Up 1234567 %.", "Up 1,234,567 %."),
            ("It has 123456 views.", "It has 123456 views."),
            ("It costs $1234567.", "It costs $1234567."),
            ("It is 0012345 bytes.", "It is 0012345 bytes."),
            // Digits of another script are not read out as a code.
            ("Code ١٢٣٤٥ now.", "Code ١٢٣٤٥ now."),
        ])
        // Called directly, any whitespace between a quantity and its unit, a line break or a
        // no-break space included; a reply never hands it a line break (`words` says a line at a time).
        for unbroken in ["At 25000\nfeet", "Up 12345\n%", "At 40000\n°", "At 25000\u{00A0}km",
                         "Up 12345\u{202F}%", "At 25000 \n feet"] {
            XCTAssertEqual(Speakable.codes(unbroken), unbroken, unbroken.debugDescription)
        }
        XCTAssertEqual(Speakable.codes("Code 12345\nnext"), "Code one two three four five\nnext")
        // A reply's emphasis does not part a number from what follows it on its line; a line is
        // said by itself, as the voice says it as soon as it ends.
        check([
            ("At 25000\nfeet.", "At two five zero zero zero\nfeet."),
            ("Your PIN is 48291\nDays left: 3.", "Your PIN is four eight two nine one\nDays left: 3."),
            ("Call 415-555-0123\nCode for the gate: 4821.", "Call four one five, five five five, zero one two three\nCode for the gate: 4821."),
            ("At **25000** feet.", "At 25000 feet."),
            ("Up *12345*%.", "Up 12345%."),
            ("Code 48291\nnext.", "Code four eight two nine one\nnext."),
            ("Call **415**-555-0123.", "Call four one five, five five five, zero one two three."),
            ("Costs **$4.50**.", "Costs 4 dollars fifty."),
        ])
    }

    /// The spoken-turn line tells the mind what the listener hears in a block's place, so its
    /// words are the voice's own: "See code block N" with N the block's number from 1 in the
    /// order the reply writes them, which is the caption's, and "A table with N rows".
    @MainActor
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

    /// A reply is read as it is written, a settled stretch at a time (`Speaker.settled`), and when
    /// it lands only the sentences past those already queued are read (`dropFirst(queued)`). So a
    /// number rewritten for the voice reads alike in every settled stretch and in the whole: what
    /// was queued from a stretch is the start of the whole reply's reading, word for word.
    @MainActor
    func testANumberReadsAlikeAsTheReplyIsWrittenAndWhenItLands() {
        let replies = [
            "Call 555-123-4567 ext. 89 please. Thanks.",
            "Call +44 20 7946 0958. Or 415-555-0123. Bye now.",
            "Dial 1-800-MY-APPLE. Or 1-800-692-7753 ext. 4. That is all. Bye now.",
            "Your code is 482913. It costs $4.50. About 482,913 people. Done.",
            "It is 12500 km. Pi is 3.14159. The serial is 31415926! Open build/12345.log now. Done.",
            "Tea is £2.40. Then $4.50-$5.00. Then $0.50. Done.",
            // A line is said by itself, whatever the line after it opens with.
            "Done. At 25000\nfeet up. Then more.",
            "At 25000\nCode 48291\nkm away. Done.",
            "Code 48291\n\nMinutes later. Done.",
            "At **25000**\nfeet up. Done.",
            "Up *12345*\n%. Done.",
            "At _25000_\nkm. Done.",
            "A 12345. \nNext. Done.",
            "Climb to 25000\nfeet and hold 30000\nfeet after. Done.",
            "You walked 12450\nsteps today and 10233\nsteps yesterday. Done.",
            "At **25000**\nfeet, then **30000**\nfeet. Done.",
            "At 25000\nfeet 48291\nkm. Done.",
            "Your order is [482913](https://shop.example.com/orders/482913)\nItems: 2, arriving Friday. Done.",
            "Flight level [35000](https://example.com/fl)\nfeet is cruising. Done.",
            "At 25000&nbsp;\nfeet up. Done.",
            "Front desk: 555 0123\nCode for the gate: 4821. Done.",
            "At 25000\u{2028}feet up. Done.",
            "Up 12345\u{0B}%. Done.",
        ]
        for reply in replies {
            let whole = Speaker.spoken(reply).map(\.text)
            var before = ""
            for cut in reply.indices {
                let settled = Speaker.settled(String(reply[..<cut]))
                XCTAssertTrue(settled.hasPrefix(before), "settled \(settled.debugDescription) after \(before.debugDescription)")
                before = settled
                let queued = Speaker.spoken(settled).map(\.text)
                XCTAssertEqual(Array(whole.prefix(queued.count)), queued,
                               "reply: \(reply.debugDescription), written up to: \(String(reply[..<cut]).debugDescription)")
            }
        }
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
