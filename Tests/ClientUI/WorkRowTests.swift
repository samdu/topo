import XCTest

/// The work row's three depths on the screen of a running app: the chat launched over the `long`
/// fixture with `TOPO_DEBUG_WORK=steps` (`DebugRun.work`), whose steps stand under the last turn
/// of the person's. Closed, it says the count of calls; a tap opens a line per step; a tap on a
/// line opens that step in full; "show all" opens a long result on its sheet. Each depth is
/// attached.
@MainActor
final class WorkRowTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testTheRowOpensToItsStepsAndAStepToItsInputAndResult() throws {
        let app = ChatReading.launch(transcript: "long", tuning: "", environment: ["TOPO_DEBUG_WORK": "steps"])
        let closed = app.buttons["4 calls"]
        XCTAssertTrue(closed.waitForExistence(timeout: 60), "the closed row and its count")
        XCTAssertFalse(app.staticTexts["Grep"].exists, "the steps are drawn while the row is closed")
        ChatReading.attach(app, "1 closed", to: self)

        closed.tap()
        let bash = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "Compare with last week's log")).firstMatch
        XCTAssertTrue(bash.waitForExistence(timeout: 10), "the open row's line for the Bash call")
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", "command: diff")).firstMatch.exists,
                       "the Bash call's input is drawn before its line is opened")
        ChatReading.attach(app, "2 open", to: self)

        bash.tap()
        let command = app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", "command: diff")).firstMatch
        XCTAssertTrue(command.waitForExistence(timeout: 10), "the Bash call's command, opened")
        XCTAssertTrue(app.staticTexts["grep: last-week.log: No such file or directory"].exists, "its result")
        ChatReading.attach(app, "3 a call opened", to: self)

        let thought = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "thought")).firstMatch
        thought.tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", "The person wants to know")).firstMatch
            .waitForExistence(timeout: 10), "the thought's text, opened")

        let search = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "certificate rotation warning")).firstMatch
        search.tap()
        let all = app.buttons["show all"].firstMatch
        XCTAssertTrue(all.waitForExistence(timeout: 10), "a long result shows its head and a way to all of it")
        ChatReading.attach(app, "4 a thought and a long result opened", to: self)
        all.tap()
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 10), "the sheet with the whole result")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "(60 of 60)")).firstMatch.exists,
                      "the sheet holds the result's last line")
        ChatReading.attach(app, "5 the whole result", to: self)
    }

    /// A call made after the reply's first paragraph is drawn between its paragraphs, and the
    /// calls before any word stay under the person's turn: the `between` fixture's reply with
    /// `TOPO_DEBUG_WORK=between`'s steps.
    func testACallMadeBetweenTwoParagraphsIsDrawnBetweenThem() throws {
        let app = ChatReading.launch(transcript: "between", tuning: "", environment: ["TOPO_DEBUG_WORK": "between"])
        let lead = app.buttons["2 calls"]
        let middle = app.buttons["1 call"]
        XCTAssertTrue(lead.waitForExistence(timeout: 60), "the row under the person's turn")
        XCTAssertTrue(middle.waitForExistence(timeout: 10), "the row between the paragraphs")
        let first = app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", "The warnings doubled")).firstMatch
        let second = app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", "They are the scheduled")).firstMatch
        XCTAssertTrue(first.exists && second.exists, "both paragraphs are drawn")
        ChatReading.attach(app, "between", to: self)
        XCTAssertLessThan(lead.frame.maxY, first.frame.minY, "the calls before any word are drawn above the reply")
        XCTAssertGreaterThanOrEqual(middle.frame.minY, first.frame.maxY, "the search is drawn above the first paragraph's end")
        XCTAssertLessThanOrEqual(middle.frame.maxY, second.frame.minY, "the search is drawn below the second paragraph's start")
        middle.tap()
        XCTAssertTrue(app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "certificate rotation warning")).firstMatch
            .waitForExistence(timeout: 10), "the row between the paragraphs opens to its step")
    }

    /// A row opened in the reply being written is still open once the log's reply is drawn in its
    /// place: the `landing` fixture lands its reply, a paragraph longer, a moment after a row opens.
    func testARowOpenedInTheReplyBeingWrittenStaysOpenWhenItLands() throws {
        let app = ChatReading.launch(transcript: "between", tuning: "", environment: ["TOPO_DEBUG_WORK": "landing"])
        let middle = app.buttons["1 call"]
        XCTAssertTrue(middle.waitForExistence(timeout: 60), "the row in the reply being written")
        XCTAssertFalse(app.staticTexts["That's all for now."].exists, "the reply landed before the row was opened")
        middle.tap()
        let line = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "certificate rotation warning")).firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 10), "the row opened to its step")
        XCTAssertTrue(app.staticTexts["That's all for now."].waitForExistence(timeout: 15), "the reply did not land")
        ChatReading.attach(app, "landed", to: self)
        XCTAssertTrue(line.exists, "the row closed as the reply landed")
    }

    /// Holding a row drawn between a reply's words opens no menu of the reply's; holding the
    /// reply's words does, and its Copy is the whole reply's (`TurnMenu.items`, handed the turn).
    func testHoldingARowInAReplyOpensNoMenuAndHoldingItsWordsDoes() throws {
        let app = ChatReading.launch(transcript: "between", tuning: "", environment: ["TOPO_DEBUG_WORK": "between"])
        let middle = app.buttons["1 call"]
        XCTAssertTrue(middle.waitForExistence(timeout: 60), "the row between the paragraphs")
        middle.press(forDuration: 1.2)
        XCTAssertFalse(app.buttons["Copy"].waitForExistence(timeout: 3), "holding the row opened the reply's menu")
        // The press reached the row as a tap, if anything: close it again for the next hold.
        if app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "certificate rotation warning")).firstMatch.exists {
            middle.tap()
        }
        let first = app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", "The warnings doubled")).firstMatch
        first.press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Copy"].waitForExistence(timeout: 5), "holding the reply's words opened no menu")
        ChatReading.attach(app, "held words", to: self)
    }

    /// The settings sheet's `Show Topo's steps` turned off takes the row away from the chat at
    /// once, and turned on again brings it back.
    func testTheSettingsSwitchHidesTheRowAndShowsItAgain() throws {
        let app = ChatReading.launch(transcript: "long", tuning: "", environment: ["TOPO_DEBUG_WORK": "steps"])
        XCTAssertTrue(app.buttons["4 calls"].waitForExistence(timeout: 60), "the closed row and its count")
        flip(app)
        XCTAssertTrue(app.buttons["4 calls"].waitForNonExistence(timeout: 10), "the row is still drawn with the switch off")
        ChatReading.attach(app, "switched off", to: self)
        flip(app)
        XCTAssertTrue(app.buttons["4 calls"].waitForExistence(timeout: 10), "the row did not come back with the switch on")
    }

    /// Opens the settings from the badge, flips `Show Topo's steps` and closes them with Done.
    private func flip(_ app: TopoApplication) {
        app.buttons["topo-debug-chat"].tap()
        let settings = app.navigationBars["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10), "the tap did not open the settings")
        let toggle = app.switches["tuning-steps"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10), "the settings have no switch for the steps")
        let before = toggle.value as? String
        toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap()
        XCTAssertTrue(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value != %@", before ?? ""),
                                                                      object: toggle)], timeout: 5) == .completed,
                      "the switch did not change")
        settings.buttons["Done"].tap()
        XCTAssertTrue(settings.waitForNonExistence(timeout: 10), "Done did not close the settings")
    }

    /// With the look's `work.shown` false the row is not drawn: the same fixture, no count of calls.
    func testALookWithTheStepsHiddenDrawsNoRow() throws {
        let app = ChatReading.launch(transcript: "long", tuning: "", look: #"{"work": {"shown": false}}"#,
                                     environment: ["TOPO_DEBUG_WORK": "steps"])
        XCTAssertTrue(app.staticTexts["Any time."].waitForExistence(timeout: 60), "the transcript's last reply was not drawn")
        XCTAssertFalse(app.buttons["4 calls"].exists, "the row was drawn with the steps hidden")
        ChatReading.attach(app, "hidden", to: self)
    }
}
