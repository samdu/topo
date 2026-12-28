import XCTest

/// On a phone with room for one of the two, a launch is the chat, the button in its bar brings the
/// Things forward, and the one there goes back.
final class ThingsScreenTests: XCTestCase {
    @MainActor
    func testTheButtonInEachBarGoesToTheOther() throws {
        let app = launch()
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

    /// Nothing in the Things lowers the chat's keyboard, so going there does, and what was written stays.
    @MainActor
    func testGoingToTheThingsLowersTheKeyboardAndKeepsWhatWasWritten() throws {
        let app = ChatReading.launch(transcript: "links", tuning: "", softwareKeyboard: true)
        defer { app.terminate() }
        ChatReading.raiseKeyboard(app)
        ChatReading.field(app).typeText("bins")
        app.buttons["chat-things"].tap()
        XCTAssertTrue(app.buttons["things-chat"].waitForExistence(timeout: 5))
        XCTAssertTrue(ChatReading.keyboardGone(app), "the keyboard is over the Things")
        app.buttons["things-chat"].tap()
        let left = app.descendants(matching: .any)[DraftRowTests.row]
        XCTAssertTrue(left.waitForExistence(timeout: 5), "what was written went with the keyboard")
        XCTAssertEqual(left.label, "bins")
    }

    /// A failure stands until it is put right and has the button's room, so the way is in the
    /// composer's menu.
    @MainActor
    func testTheThingsAreReachedFromTheMenuWhileAFailureStands() throws {
        let app = launch(notices: "error")
        defer { app.terminate() }

        let more = app.buttons["composer-more"]
        XCTAssertTrue(more.waitForExistence(timeout: 30))
        XCTAssertFalse(app.buttons["chat-things"].exists, "the button keeps the room the failure needs")
        more.tap()
        let show = app.buttons["Show Things"]
        XCTAssertTrue(show.waitForExistence(timeout: 5), "no way to the Things in the menu")
        show.tap()
        XCTAssertTrue(app.buttons["things-chat"].waitForExistence(timeout: 5))
    }

    @MainActor
    private func launch(notices: String = "none") -> TopoApplication {
        let app = TopoLaunch.app()
        app.launchEnvironment["TOPO_DEBUG_NOTICES"] = notices
        app.launchEnvironment["TOPO_CLAUDE_SETUP_TOKEN"] = "ui-test-placeholder"
        app.launchEnvironment["TOPO_DEBUG_OUTBOX"] = ""
        app.launchEnvironment["TOPO_DEBUG_TRANSCRIPT"] = "empty"
        app.launchEnvironment["TOPO_DEBUG_EAR"] = "loading"
        app.launchEnvironment["TOPO_DEBUG_VOICE"] = "loading"
        app.launchArguments += ["-firstRunAnswered", "YES"]
        app.launch()
        ChatReading.dismissAccountAlert()
        return app
    }
}
