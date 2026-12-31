import TopoTools
import XCTest

final class ThingsSkillTests: XCTestCase {
    /// Both hand the work to an agent in the background. The phone's alone is told of the transcripts
    /// it keeps and of what draws a Thing.
    func testBothHandTheWorkOnAndOnlyThePhonesKeepsTranscripts() {
        let hub = ThingsSkill.hub(memory: "/home/of/memory"), phone = ThingsSkill.phone
        for text in [hub, phone] { XCTAssertTrue(text.contains("Agent tool and in the background") && text.contains("SendMessage"), text) }
        for word in ["topo thing agents", "topo thing resume", "topo thing show", "/home/topo/"] {
            XCTAssertFalse(hub.contains(word), word)
            XCTAssertTrue(phone.contains(word), word)
        }
        for text in [hub, phone] { XCTAssertTrue(text.contains("**`AGENTS.md`** is the Thing's brief")) }
        XCTAssertTrue(hub.contains("`/home/of/memory/things/NAME/`"), hub)
    }
}
