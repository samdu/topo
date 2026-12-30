import XCTest

/// The chat's two screens before there is a conversation, as the app draws them: the question
/// over a log read and found empty, and the placeholder over a log not read yet. Each is reached
/// through `TOPO_DEBUG_LOG`, a stand-in for iCloud's log that takes no save and answers every
/// read with nothing, or fails every read. And a new phone's first screen over a conversation
/// that is long and still arriving (`slow`).
@MainActor
final class FirstRunScreenTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    /// Over an empty log the chat asks the question, Topo holding it on a sign with the line
    /// under the transcript saying the rest, and the answer typed into the composer goes on the
    /// line: the question goes and the words are in the transcript as a turn on its way. The
    /// stand-in takes no save, so nothing here shows the turn reaching a log, and the launch
    /// argument that asks the question on every run also keeps `firstRunAnswered` from being
    /// what takes it away.
    func testAnEmptyLogAsksTheQuestionAndItsAnswerIsDrawnOnItsWay() {
        clearOutboxAfter()
        let app = launch(log: "empty")
        let question = app.descendants(matching: .any).matching(identifier: "first-run").firstMatch
        XCTAssertTrue(question.waitForExistence(timeout: 60), "an empty log asked nothing")
        XCTAssertTrue(question.label.hasPrefix("What did you forget this week?"), "the question says \"\(question.label)\"")
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "reading-log").firstMatch.exists,
                       "the placeholder stands over a log that has been read")
        attach(app, "first-run-question")

        ChatReading.raiseKeyboard(app)
        let field = ChatReading.field(app)
        field.typeText("The bins on Thursday")
        app.buttons["Send"].tap()

        let gone = NSPredicate(format: "exists == false")
        wait(for: [expectation(for: gone, evaluatedWith: question)], timeout: 20)
        XCTAssertTrue(app.staticTexts["The bins on Thursday"].waitForExistence(timeout: 20),
                      "the answer is not in the transcript")
        attach(app, "first-run-answered")
    }

    /// Until the log has been read the chat says it is reading it, and asks nothing.
    func testAnUnreadLogSaysItIsBeingReadAndAsksNothing() {
        let app = launch(log: "unread")
        let reading = app.descendants(matching: .any).matching(identifier: "reading-log").firstMatch
        XCTAssertTrue(reading.waitForExistence(timeout: 60), "an unread log drew no placeholder")
        XCTAssertTrue(reading.label.hasSuffix("Reading your conversation…"), "the placeholder says \"\(reading.label)\"")
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "first-run").firstMatch.exists,
                       "the question was asked before the log was read")
        attach(app, "reading-log")
    }

    /// A new phone over a long conversation: its end is on the screen, and what is said goes in
    /// the log, while iCloud is still giving the rest, which then takes its place above.
    func testALongConversationIsReadFromItsEndWhileTheRestArrives() {
        clearOutboxAfter()
        let app = launch(log: "slow")
        let asked = Date()
        let last = app.staticTexts["Answer 1000"]
        XCTAssertTrue(last.waitForExistence(timeout: 35), "the conversation's end was not drawn while the rest was on its way")
        // The stand-in's feed answers 45 seconds after it was first asked, which is after the launch.
        XCTAssertLessThan(Date().timeIntervalSince(asked), 38, "the end came no sooner than the whole would have")
        attach(app, "first-read-end")
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "first-run").firstMatch.exists,
                       "a conversation still arriving was taken for none")

        ChatReading.raiseKeyboard(app)
        ChatReading.field(app).typeText("Still here")
        app.buttons["Send"].tap()
        XCTAssertTrue(app.staticTexts["Still here"].waitForExistence(timeout: 10), "what was said is not in the transcript")
        attach(app, "first-read-said")
        // No login answers, so the turn ends in a failure, which leaves the transcript at its end.
        staysPut(app.staticTexts["Still here"], in: app, until: asked.addingTimeInterval(60))
        XCTAssertFalse(app.staticTexts["Answer 20"].exists)
        // The control that asks again takes its room from under the last turn and not over it.
        let again = app.buttons["Unfinished: ask \"Still here\" again"]
        XCTAssertTrue(again.waitForExistence(timeout: 60), "the turn did not end")
        Thread.sleep(forTimeInterval: 1)
        attach(app, "first-read-ended")
        // Its time is under it, and shown too.
        XCTAssertLessThanOrEqual(app.staticTexts["Still here"].frame.maxY + 20, again.frame.minY, "the control covers the last turn")
    }

    /// The rest arriving while the person reads further up moves nothing under them, and is there
    /// to be scrolled to.
    func testTheRestArrivingLeavesAReaderWhereTheyAre() {
        clearOutboxAfter()
        let app = launch(log: "slow")
        let asked = Date()
        XCTAssertTrue(app.staticTexts["Answer 1000"].waitForExistence(timeout: 35))
        app.swipeDown(velocity: .slow)
        // One in the middle of the screen, clear of the bar over it and the pane under it.
        let middle = app.frame.height * 0.3...app.frame.height * 0.7
        let read = (980...998).reversed().map { app.staticTexts["Answer \($0)"] }.first { $0.exists && middle.contains($0.frame.midY) }
        guard let read else { return XCTFail("nothing further up is on the screen") }
        staysPut(read, in: app, until: asked.addingTimeInterval(60))
        let older = app.staticTexts["Answer 960"]
        for _ in 0..<25 where !older.exists { app.swipeDown(velocity: .fast) }
        XCTAssertTrue(older.exists, "the older messages did not take their place above")
        attach(app, "first-read-older")
    }

    /// Nothing moves `element` on the screen from now to `end`, when the history has arrived.
    private func staysPut(_ element: XCUIElement, in app: TopoApplication, until end: Date) {
        // The scroll before this is over once two looks agree.
        guard element.exists else { return XCTFail("\(element) is not on the screen to begin with") }
        var from = element.frame
        for _ in 0..<10 {
            Thread.sleep(forTimeInterval: 0.5)
            let now = element.frame
            if now == from { break }
            from = now
        }
        XCTAssertTrue(element.isHittable, "\(element) is not on the screen to begin with")
        XCTAssertGreaterThan(end.timeIntervalSinceNow, 18, "the history may have arrived before this began")
        attach(app, "before-the-rest")
        Thread.sleep(forTimeInterval: max(0, end.timeIntervalSinceNow))
        attach(app, "after-the-rest")
        guard element.exists, element.isHittable else { return XCTFail("the history's arrival moved \(element) off the screen") }
        // A row is put back at the top edge, so by less than a row and its time.
        XCTAssertEqual(element.frame.midY, from.midY, accuracy: 90, "the history's arrival moved \(element)")
    }

    /// What was said may stay on the line, which is on disk: the next suite's launch is not left it.
    private func clearOutboxAfter() {
        addTeardownBlock { @MainActor in
            let app = TopoApplication()
            app.launchEnvironment["TOPO_DEBUG_OUTBOX"] = ""
            app.launchEnvironment["TOPO_DEBUG_LOG"] = "unread"
            app.launchEnvironment["TOPO_CLAUDE_SETUP_TOKEN"] = "ui-test-placeholder"
            app.launchEnvironment["TOPO_DEBUG_EAR"] = "loading"
            app.launchEnvironment["TOPO_DEBUG_VOICE"] = "loading"
            app.launchArguments += ["-firstRunAnswered", "YES"]
            app.launch()
            app.terminate()
        }
    }

    private func launch(log: String) -> TopoApplication {
        let app = TopoApplication()
        app.launchEnvironment["TOPO_DEBUG_LOG"] = log
        app.launchEnvironment["TOPO_CLAUDE_SETUP_TOKEN"] = "ui-test-placeholder"
        app.launchEnvironment["TOPO_DEBUG_KEEP_SPOKEN"] = "1"
        app.launchEnvironment["TOPO_DEBUG_EAR"] = "loading"
        app.launchEnvironment["TOPO_DEBUG_VOICE"] = "loading"
        app.launchEnvironment["TOPO_DEBUG_OUTBOX"] = ""
        app.launchArguments += ["-firstRunAnswered", "NO"]
        app.launch()
        ChatReading.dismissAccountAlert()
        return app
    }

    private func attach(_ app: TopoApplication, _ name: String) {
        ChatReading.attach(app, name, to: self)
    }
}
