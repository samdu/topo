import Foundation
import Testing
@testable import TopoCore

/// The spoken mark as the log holds it. `Tests/Fixtures/spoken-turn.json` is a spoken turn's text
/// and its words, and Womble's `SpokenTurnFixtureTests` reads the same file, so either side
/// changing the form fails its own suite.
@Suite struct SpokenMarkTests {
    @Test func aSpokenTurnIsWrittenAsTheFixture() throws {
        let (text, words) = try Self.fixture()
        #expect(SpokenMark.marked(words) == text)
        #expect(SpokenMark.isSpoken(text))
        #expect(SpokenMark.words(in: text) == words)
    }

    /// A typed turn has no mark and its words are its text, whatever it says, a line that only
    /// begins like the mark included.
    @Test func aTypedTurnIsItsOwnWords() {
        for text in ["where are my keys?", "[Said aloud]", "[Said aloud] where are my keys?", "  [Said aloud]\n\nx", ""] {
            #expect(!SpokenMark.isSpoken(text))
            #expect(SpokenMark.words(in: text) == text)
        }
    }

    /// A typed turn that begins with the mark's form is written escaped, as the fixture holds it,
    /// and reads back as typed, as its own words.
    @Test func aTypedTurnInTheMarksFormIsWrittenEscaped() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/spoken-turn.json")
        let json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: String])
        let (text, words) = (try #require(json["typedText"]), try #require(json["typedWords"]))
        #expect(SpokenMark.typed(words) == text)
        #expect(!SpokenMark.isSpoken(text))
        #expect(SpokenMark.words(in: text) == words)
    }

    /// Every typed string comes back as typed, and every spoken one as said, escapes and all; only
    /// a string that reaches the mark's form through escapes gains one.
    @Test func everyStringRoundTrips() {
        let form = SpokenMark.marker + "\n\n"
        for words in ["where are my keys?", "", form, form + "x", "\\" + form + "x", "\\\\" + form, "\\x",
                      "\\", " " + form, SpokenMark.marker, String(form.dropLast()) + "x"] {
            let typed = SpokenMark.typed(words)
            #expect(!SpokenMark.isSpoken(typed), "\(words.debugDescription) typed reads as spoken")
            #expect(SpokenMark.words(in: typed) == words, "\(words.debugDescription) typed")
            #expect(SpokenMark.isSpoken(SpokenMark.marked(words)))
            #expect(SpokenMark.words(in: SpokenMark.marked(words)) == words, "\(words.debugDescription) said")
        }
        #expect(SpokenMark.typed("where are my keys?") == "where are my keys?", "text not in the form is written as it is")
        #expect(SpokenMark.typed("\\x") == "\\x")
    }

    /// Text no writer of this build produced is read as if it had: a person's turn from before
    /// the escape that is the form reads as spoken, and one that is backslashes then the form
    /// reads with one backslash fewer.
    @Test func aTurnFromBeforeTheEscapeIsReadAsThisWritersOwn() {
        let form = SpokenMark.marker + "\n\n"
        #expect(SpokenMark.isSpoken(form + "x"))
        #expect(SpokenMark.words(in: "\\" + form + "x") == form + "x")
        #expect(SpokenMark.words(in: "\\\\" + form + "x") == "\\" + form + "x")
        #expect(SpokenMark.words(in: "\\ " + form) == "\\ " + form, "a backslash not reaching the form is the text's own")
    }

    /// The words under the mark are given back exactly, whitespace and later lines included.
    @Test func theWordsUnderTheMarkAreUntouched() {
        let words = "  first line\n\n[Said aloud]\n\nsecond\n"
        #expect(SpokenMark.words(in: SpokenMark.marked(words)) == words)
    }

    /// The Thing a person had open goes with their words, typed or said, and comes off them again.
    @Test func theOpenThingIsWrittenAsTheFixture() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/spoken-turn.json")
        let json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: String])
        let thing = try #require(OpenThing(slug: "packing", title: "Packing, for Rome")), words = try #require(json["openWords"])
        #expect(SpokenMark.typed(words, open: thing) == json["openText"])
        #expect(SpokenMark.marked(words, open: thing) == json["openSpokenText"])
    }

    @Test func everyStringRoundTripsWithAThingOpen() throws {
        let thing = try #require(OpenThing(slug: "a", title: "One] \n\n[two"))
        #expect(!thing.title.contains("\n"))
        let form = SpokenMark.typed("", open: OpenThing(slug: "b", title: "B")), said = SpokenMark.marker + "\n\n"
        for words in ["look at this", "", form, form + "x", "\\" + form, "\\\\" + form + "x", said + form, said, "\\" + said, form + said,
                      "[Open: things/]\n\n", "[Open: things/B, x]\n\ny", "\\x"] {
            for open in [thing, nil] {
                let typed = SpokenMark.typed(words, open: open), marked = SpokenMark.marked(words, open: open)
                #expect(!SpokenMark.isSpoken(typed), "\(words.debugDescription)")
                #expect(SpokenMark.isSpoken(marked))
                for text in [typed, marked] {
                    #expect(SpokenMark.words(in: text) == words, "\(text.debugDescription)")
                    #expect(SpokenMark.open(in: text) == open, "\(text.debugDescription)")
                }
            }
        }
        #expect(OpenThing(slug: "../x", title: "x") == nil)
    }

    static func fixture() throws -> (text: String, words: String) {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/spoken-turn.json")
        let json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: String])
        return (try #require(json["text"]), try #require(json["words"]))
    }
}
