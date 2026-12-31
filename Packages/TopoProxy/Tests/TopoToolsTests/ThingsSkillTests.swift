import TopoTools
import XCTest

final class ThingsSkillTests: XCTestCase {
    /// Both hand the work to an agent in the background. The phone's alone is told of the transcripts
    /// it keeps. Both draw a Thing and put one on the screen, the hub's on a device.
    func testBothHandTheWorkOnAndOnlyThePhonesKeepsTranscripts() {
        let hub = ThingsSkill.hub(memory: "/home/of/memory"), phone = ThingsSkill.phone
        for text in [hub, phone] { XCTAssertTrue(text.contains("Agent tool and in the background") && text.contains("SendMessage"), text) }
        for word in ["topo thing agents", "topo thing resume", "/home/topo/"] {
            XCTAssertFalse(hub.contains(word), word)
            XCTAssertTrue(phone.contains(word), word)
        }
        for word in ["topo thing show", "topo thing draw", "topo thing look"] { XCTAssertTrue(hub.contains(word) && phone.contains(word), word) }
        XCTAssertTrue(hub.contains("topo --device ipad thing show") && !phone.contains("--device"))
        for text in [hub, phone] { XCTAssertTrue(text.contains("**`AGENTS.md`** is the Thing's brief")) }
        XCTAssertTrue(hub.contains("`/home/of/memory/things/NAME/`"), hub)
    }
}
