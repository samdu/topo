import XCTest

/// `spoken-turn.json` (`Packages/TopoCore/Tests/Fixtures`) is a spoken turn's text as the log holds
/// it and the words said; TopoCore's `SpokenMarkTests` holds the writer to the same file. Womble
/// draws a person's turn as its words, without the mark, and Topo's turns as written.
final class SpokenTurnFixtureTests: XCTestCase {
    func testASpokenTurnIsDrawnAsItsWords() throws {
        let (text, words) = try load()
        XCTAssertEqual(try turn(role: "person", text: text).words, words)
        XCTAssertEqual(try turn(role: "person", text: words).words, words, "a typed turn is its own words")
        XCTAssertEqual(try turn(role: "assistant", text: text).words, text, "only a person's turn carries the mark")
    }

    /// A typed turn in the mark's form is logged escaped and drawn as typed.
    func testATypedTurnInTheMarksFormIsDrawnAsTyped() throws {
        let url = try XCTUnwrap(Bundle(for: Marker.self).url(forResource: "spoken-turn", withExtension: "json"))
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: String])
        let (text, words) = (try XCTUnwrap(json["typedText"]), try XCTUnwrap(json["typedWords"]))
        XCTAssertEqual(try turn(role: "person", text: text).words, words)
        XCTAssertEqual(try turn(role: "assistant", text: text).words, text)
    }

    /// The Thing the person had open is what the mind is told, not what was said.
    func testTheOpenThingIsNotDrawn() throws {
        let url = try XCTUnwrap(Bundle(for: Marker.self).url(forResource: "spoken-turn", withExtension: "json"))
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: String])
        let words = try XCTUnwrap(json["openWords"]), text = try XCTUnwrap(json["openText"])
        XCTAssertEqual(try turn(role: "person", text: text).words, words)
        XCTAssertEqual(try turn(role: "person", text: XCTUnwrap(json["openSpokenText"])).words, words)
        XCTAssertEqual(try turn(role: "person", text: "\\" + text).words, text, "typed in the form")
        XCTAssertEqual(try turn(role: "person", text: XCTUnwrap(json["openMarkText"])).words, json["openMarkWords"])
        for name in ["notOpenLine", "notOpenTab", "notOpenControl", "notOpenBracket"] {
            let typed = try XCTUnwrap(json[name])
            XCTAssertEqual(try turn(role: "person", text: typed).words, typed, name)
        }
    }

    /// As TopoCore reads it: text that is backslashes then the mark's form
    /// reads with one backslash fewer, whoever wrote it.
    func testBackslashesBeforeTheMarksFormLoseOne() throws {
        XCTAssertEqual(try turn(role: "person", text: "\\\\" + Turn.spokenMark + "x").words, "\\" + Turn.spokenMark + "x")
        XCTAssertEqual(try turn(role: "person", text: "\\ " + Turn.spokenMark).words, "\\ " + Turn.spokenMark)
    }

    private func turn(role: String, text: String) throws -> Turn {
        let fields: [String: Any] = ["device": "phone", "sequence": NSNumber(value: 3), "role": role,
                                     "text": text, "at": Date(timeIntervalSince1970: 1_793_000_000)]
        return try XCTUnwrap(Turn(recordName: "turn/phone/3", fields: fields))
    }

    private func load() throws -> (text: String, words: String) {
        let url = try XCTUnwrap(Bundle(for: Marker.self).url(forResource: "spoken-turn", withExtension: "json"),
                                "spoken-turn.json is not in the bundle")
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: String])
        return (try XCTUnwrap(json["text"]), try XCTUnwrap(json["words"]))
    }

    private final class Marker {}
}
