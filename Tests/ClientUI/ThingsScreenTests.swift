import XCTest

/// On a phone with room for one of the two, a launch is the chat, the button in its bar brings the
/// Things forward, and the one there goes back.
final class ThingsScreenTests: XCTestCase {
    @MainActor
    func testTheButtonInEachBarGoesToTheOther() throws {
        let app = TopoLaunch.app()
        app.launchEnvironment["TOPO_CLAUDE_SETUP_TOKEN"] = "ui-test-placeholder"
        app.launchEnvironment["TOPO_DEBUG_OUTBOX"] = ""
        app.launchEnvironment["TOPO_DEBUG_TRANSCRIPT"] = "empty"
        app.launchEnvironment["TOPO_DEBUG_EAR"] = "loading"
        app.launchEnvironment["TOPO_DEBUG_VOICE"] = "loading"
        app.launchArguments += ["-firstRunAnswered", "YES"]
        app.launch()
        ChatReading.dismissAccountAlert()
        defer { app.terminate() }

        let toThings = app.buttons["chat-things"]
        let toChat = app.buttons["things-chat"]
        XCTAssertTrue(toThings.waitForExistence(timeout: 30), "a launch is the chat, with the way to the Things in its bar")
        XCTAssertFalse(toChat.exists, "the Things are out of reach while the chat is in front")
        toThings.tap()
        XCTAssertTrue(toChat.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Nothing here yet"].exists)
        XCTAssertFalse(toThings.exists, "the chat is out of reach while the Things are in front")
        toChat.tap()
        XCTAssertTrue(toThings.waitForExistence(timeout: 5))
    }
}
