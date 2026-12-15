import Testing
@testable import TopoTurn

struct SpokenTurnTests {
    /// A spoken turn's words are the person's, untouched, then the line after a blank line.
    @Test func aSpokenTurnsWordsAreFollowedByTheLine() {
        #expect(SpokenTurn.words("  where are my keys?\n", spoken: true) == "  where are my keys?\n\n\n" + SpokenTurn.line)
    }

    /// A typed turn's words are given as they are.
    @Test func aTypedTurnsWordsAreTheirOwn() {
        #expect(SpokenTurn.words("where are my keys?", spoken: false) == "where are my keys?")
    }

    /// The line says what Sam asked the mind be told: read aloud, a few short sentences, a tool
    /// call's cost said plainly, a code block or a table named rather than read, and multi-step
    /// work delegated.
    @Test func theLineSaysEachThingTheMindIsTold() {
        let line = SpokenTurn.line.lowercased()
        for said in ["read aloud", "few short sentences", "tool call", "seconds", "code block", "table", "delegate multi-step work"] {
            #expect(line.contains(said), "the line does not say \(said)")
        }
        #expect(SpokenTurn.line.hasPrefix("[") && SpokenTurn.line.hasSuffix("]"))
    }
}
