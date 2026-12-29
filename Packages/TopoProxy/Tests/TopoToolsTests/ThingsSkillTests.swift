import TopoTools
import XCTest

final class ThingsSkillTests: XCTestCase {
    /// What an agent in the background reports after the turn is dropped by the hub's mind, so its
    /// skill has it do the work itself. The phone's hands it on, and is told of the transcripts it keeps.
    func testTheHubsMindDoesTheWorkItselfAndThePhonesHandsItOn() {
        let hub = ThingsSkill.hub(memory: "/home/of/memory"), phone = ThingsSkill.phone
        XCTAssertTrue(hub.contains("do not hand it to an agent in the background"), hub)
        for word in ["Agent tool", "SendMessage", "topo thing agents", "topo thing resume", "topo thing show", "/home/topo/"] {
            XCTAssertFalse(hub.contains(word), word)
            XCTAssertTrue(phone.contains(word), word)
        }
        for text in [hub, phone] { XCTAssertTrue(text.contains("**`AGENTS.md`** is the Thing's brief")) }
        XCTAssertTrue(hub.contains("`/home/of/memory/things/NAME/`"), hub)
    }
}
