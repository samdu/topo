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

    /// The words under the mark are given back exactly, whitespace and later lines included.
    @Test func theWordsUnderTheMarkAreUntouched() {
        let words = "  first line\n\n[Said aloud]\n\nsecond\n"
        #expect(SpokenMark.words(in: SpokenMark.marked(words)) == words)
    }

    static func fixture() throws -> (text: String, words: String) {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/spoken-turn.json")
        let json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: String])
        return (try #require(json["text"]), try #require(json["words"]))
    }
}
