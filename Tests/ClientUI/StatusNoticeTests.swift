import UIKit
import XCTest

/// Where the chat's notices are drawn: in the navigation bar beside the badge, and not over the
/// composer. Only a running app lays out a toolbar, so this is a UI test.
///
/// The turn never settles: the app is launched with `TOPO_DEBUG_REPLY_DELAY`, which holds the
/// harness before the model call, so the status of the turn in flight stands for the length of
/// the test. The three things a notice says are each held on their own off `TOPO_DEBUG_NOTICES`,
/// which puts them in the bar whatever the harness is doing.
@MainActor
final class StatusNoticeTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testTheNoticesAreInTheNavigationBarBesideTheBadge() throws {
        let app = launch()
        let flank = app.buttons["Type instead"]
        XCTAssertTrue(flank.waitForExistence(timeout: 60), "the chat screen, with the glass under it")
        flank.tap()
        let field = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'What to say'")).firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), "the mark put no field in the glass")
        field.typeText("What's the weather like?")
        app.buttons["Send"].tap()

        let notices = app.descendants(matching: .any).matching(identifier: "topo-notices").firstMatch
        let found = notices.waitForExistence(timeout: 30)
        if !found {
            attach(app)
            let tree = XCTAttachment(string: app.debugDescription + "\n\nREPORT " + String(describing: app.buttons["topo-debug-chat"].value))
            tree.name = "tree"
            tree.lifetime = .keepAlways
            add(tree)
        }
        XCTAssertTrue(found, "a turn went and no notice said so")
        let words = notices.staticTexts.firstMatch
        XCTAssertTrue(words.waitForExistence(timeout: 10), "the notices hold no words")
        let held = expectation(for: NSPredicate(format: "label == %@", Self.heldTurn), evaluatedWith: words)
        XCTAssertEqual(XCTWaiter.wait(for: [held], timeout: 10), .completed,
                       "the notice says \"\(words.label)\", not what a held turn says: \(Self.heldTurn)")

        let badge = app.buttons["topo-debug-chat"]
        XCTAssertTrue(badge.waitForExistence(timeout: 10), "no badge in the navigation bar")
        attach(app)
        XCTAssertLessThanOrEqual(abs(words.frame.midY - badge.frame.midY), badge.frame.height / 2,
                                 "the notice \"\(words.label)\" at \(words.frame) is not in the bar beside the badge at \(badge.frame)")
        let inFlight = app.descendants(matching: .any)["draft-row"]
        XCTAssertTrue(inFlight.waitForExistence(timeout: 10), "the turn on its way is not drawn at the end of the transcript")
        XCTAssertLessThanOrEqual(words.frame.maxY, inFlight.frame.minY,
                                 "the notice at \(words.frame) is under the row at \(inFlight.frame)")
    }

    /// The tallest notices the bar is given, held in it in the running app: the failure, which
    /// takes two lines, and the longest status with its count beside the spinner, each at a look
    /// whose notice font is absurdly large. Each is in the harness's words, at no more than two
    /// lines of the largest the bar holds, level with the badge, clear of it to its leading
    /// side and of the controls to their trailing side, and above the transcript's frame, where
    /// Topo's room starts, drawn whole. Every fixture's words, and each drawn whole at the
    /// default look and at this one, are `ChatNoticesRenderTests`, laid out off the bar.
    func testTheTallestNoticesStayInTheBarAtAnAbsurdFont() throws {
        let look = #"{"transcript": {"noticeFont": {"size": 400}}}"#
        let tallest = 2 * UIFont.systemFont(ofSize: 15).lineHeight + 1
        for (fixture, said) in Self.fixtures {
            let app = launch(fixture, look: look)
            let texts = try words(app, fixture)
            XCTAssertEqual(texts.map(\.label), said, "\(fixture): the notice's words")
            for text in texts {
                XCTAssertLessThanOrEqual(text.frame.height, tallest,
                                         "\(fixture): \"\(text.label)\" at \(text.frame) is more than two lines of the bar's largest")
            }
            try holdInTheBar(app, texts, fixture)
            whole(texts, in: UIFont.systemFont(ofSize: 15), fixture)
            XCTAssertFalse(app.buttons["chat-things"].exists, "\(fixture): the button to the Things keeps the room a long notice needs")
            app.terminate()
        }
    }

    /// A short notice shares the bar with the button to the Things: the longest status with none
    /// behind it, and a turn gone to another device, each whole between the controls and the
    /// button, at the default font's size and at the largest. The button takes the room
    /// `ChatNoticesRenderTests` counts for it and no more.
    func testAShortNoticeIsWholeBesideTheButtonToTheThings() throws {
        let fixtures = [("busy-alone", "Checking this device is primary…"), ("info", "Saved. Another device will answer here.")]
        // A size and not the default's text style, whose lines SwiftUI spaces wider than `UIFont` says.
        for (look, font) in [(#"{"transcript": {"noticeFont": {"size": 12}}}"#, UIFont.systemFont(ofSize: 12)),
                             (#"{"transcript": {"noticeFont": {"size": 400}}}"#, UIFont.systemFont(ofSize: 15))] {
            for (fixture, said) in fixtures {
                let app = launch(fixture, look: look)
                let texts = try words(app, fixture)
                XCTAssertEqual(texts.map(\.label), [said])
                try holdInTheBar(app, texts, fixture)
                whole(texts, in: font, fixture)
                let things = app.buttons["chat-things"]
                XCTAssertTrue(things.exists, "\(fixture): no button to the Things beside a short notice")
                XCTAssertLessThanOrEqual(app.buttons["topo-debug-chat"].frame.minX - things.frame.minX, 53.5,
                                         "the button at \(things.frame) takes more of the bar than is counted for it")
                for text in texts {
                    XCTAssertLessThanOrEqual(text.frame.maxX, things.frame.minX, "\(fixture): \(text.frame) runs into the button at \(things.frame)")
                }
                app.terminate()
            }
        }
    }

    // MARK: -

    /// The open model slider leaves the notice where it is: with a turn in flight saying where
    /// it is, the model's control opens the slider under the bar and the notice is still drawn in
    /// the bar, above it.
    func testTheOpenSliderLeavesTheNoticeInTheBar() throws {
        let app = launch("busy-long")
        let model = app.buttons["chat-model"]
        _ = try words(app, "busy-long")
        model.tap()
        let slider = app.descendants(matching: .any)["chat-models"]
        XCTAssertTrue(slider.waitForExistence(timeout: 10), "the slider did not open under a notice")
        let said = try words(app, "busy-long, with the slider open")
        try holdInTheBar(app, said, "busy-long, with the slider open")
        for text in said {
            XCTAssertLessThanOrEqual(text.frame.maxY, slider.frame.minY + 0.5, "\"\(text.label)\" at \(text.frame) is over the slider at \(slider.frame)")
        }
        attach(app, "slider-under-notice")
    }

    /// The setup's bars stand in the bar's middle when the chat has nothing to say: one for each
    /// part still to come and none for a part that is done, level with the badge and between
    /// it and the model, and each says where its part has got to. What the chat has to say takes
    /// the middle from them, and a part that failed is said there in words.
    func testTheSetupsBarsAreInTheNavigationBar() throws {
        let app = launch("none", setup: "fetching")
        let workspace = app.descendants(matching: .any).matching(identifier: "setup-Topo's workspace").firstMatch
        let hearing = app.descendants(matching: .any).matching(identifier: "setup-Hearing you").firstMatch
        XCTAssertTrue(workspace.waitForExistence(timeout: 60), "no bar for the workspace in the bar")
        XCTAssertTrue(hearing.exists, "no bar for the ear in the bar")
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "setup-Speaking").firstMatch.exists,
                       "a part that is ready has a bar")
        XCTAssertEqual(workspace.value as? String, "downloading 57 MB of 228 MB")
        XCTAssertEqual(hearing.label, "Hearing you")
        XCTAssertLessThanOrEqual(workspace.frame.maxY, hearing.frame.minY + 0.5, "the bars are not one over the other")
        try holdInTheBar(app, [workspace, hearing], "the setup's bars")
        attach(app, "setup-bars")

        let busy = launch("busy", setup: "fetching")
        _ = try words(busy, "busy over the setup")
        XCTAssertFalse(busy.descendants(matching: .any).matching(identifier: "setup-meter").firstMatch.exists,
                       "the bars are drawn beside a turn in flight")

        let failed = launch("none", setup: "failed")
        let said = try words(failed, "a part that failed")
        XCTAssertEqual(said.map(\.label), ["Topo's workspace failed: the download was refused"])
        try holdInTheBar(failed, said, "a part that failed")
    }

    /// The least a notice is drawn at, as a share of its font (`look.transcript.noticeLeastScale`):
    /// between the bar's controls and the badge a notice that does not fit its two lines is
    /// drawn smaller before any of it is cut.
    private static let leastScale: CGFloat = 0.65

    /// Each text drawn at a size its words fit at. The accessibility label is the whole string
    /// whatever the bar drew, so what is measured is the drawing's frame, and not that no word
    /// is cut: that follows from the text being scaled before it is truncated, which is the
    /// system's, and is not read off the pixels here. Words that fit the bar's two lines in `font` at the
    /// text's width are drawn as many lines tall as they take. Words that do not are drawn
    /// smaller, so shorter than two lines of `font` — a notice cut short by the line limit is
    /// exactly two tall — and they fit the two lines at the least the bar draws them.
    private func whole(_ texts: [XCUIElement], in font: UIFont, _ fixture: String) {
        for text in texts {
            let said = "\(fixture): \"\(text.label)\" at \(text.frame)"
            let lines = Self.lines(text.label, in: font, wide: text.frame.width)
            guard lines > 2 else {
                let drawn = (text.frame.height / font.lineHeight).rounded()
                XCTAssertLessThanOrEqual(lines, drawn, "\(said) takes \(lines) lines and was drawn \(drawn) tall, cut short")
                continue
            }
            XCTAssertLessThan(text.frame.height, 2 * font.lineHeight - 1,
                              "\(said) takes \(lines) lines at its font and is two of them tall: cut short and not drawn smaller")
            let least = Self.lines(text.label, in: font.withSize(font.pointSize * Self.leastScale), wide: text.frame.width)
            XCTAssertLessThanOrEqual(least, 2, "\(said) does not fit two lines at the least the bar draws it")
        }
    }

    private static func lines(_ words: String, in font: UIFont, wide: CGFloat) -> CGFloat {
        let needed = (words as NSString).boundingRect(
            with: CGSize(width: wide + 1, height: .greatestFiniteMagnitude),
            options: .usesLineFragmentOrigin, attributes: [.font: font], context: nil)
        return (needed.height / font.lineHeight).rounded()
    }

    /// What a turn held before the model call can say: where it is, or iCloud's refusal on a
    /// simulator whose iCloud read is refused.
    /// What the turn says while the reply delay holds it: the store has answered (passing
    /// "Reaching iCloud…" on the way), and no step of the model call has begun.
    private static let heldTurn = "Working…"

    /// The two `TOPO_DEBUG_NOTICES` fixtures held in the running bar and the words each has to
    /// show: the failure, and the longest status the harness sets beside the spinner and a
    /// two-digit count.
    private static let fixtures: [(String, [String])] = [
        ("error", ["iCloud refused the read. Check you're signed in on this device."]),
        ("busy-long", ["Checking this device is primary… · 11 waiting"]),
    ]

    private func launch(_ fixture: String, look: String = "{}", setup: String? = nil) -> TopoApplication {
        var environment = ["TOPO_DEBUG_NOTICES": fixture]
        if let setup { environment["TOPO_DEBUG_SETUP"] = setup }
        return ChatReading.launch(transcript: "full", tuning: "", look: look, environment: environment)
    }

    private func words(_ app: TopoApplication, _ fixture: String) throws -> [XCUIElement] {
        let notices = app.descendants(matching: .any).matching(identifier: "topo-notices").firstMatch
        XCTAssertTrue(notices.waitForExistence(timeout: 60), "\(fixture): no notice in the bar")
        XCTAssertTrue(notices.staticTexts.firstMatch.waitForExistence(timeout: 10), "\(fixture): the notices hold no words")
        attach(app, fixture)
        return notices.staticTexts.allElementsBoundByIndex
    }

    /// Every line of words level with the badge, wholly to its leading side and to the trailing
    /// side of the mute and the model, which are in the bar with it, and above the transcript's
    /// frame as the chat reports it.
    private func holdInTheBar(_ app: TopoApplication, _ texts: [XCUIElement], _ fixture: String) throws {
        let badge = app.buttons["topo-debug-chat"]
        XCTAssertTrue(badge.waitForExistence(timeout: 10), "\(fixture): no badge in the navigation bar")
        let model = app.buttons["chat-model"], mute = app.buttons["chat-mute"]
        XCTAssertTrue(model.exists && mute.exists, "\(fixture): the bar is without its model or its mute")
        XCTAssertLessThanOrEqual(mute.frame.maxX, model.frame.minX + 0.5, "\(fixture): the mute at \(mute.frame) is over the model at \(model.frame)")
        let mic = ChatReading.microphone(app)
        XCTAssertTrue(mic.waitForExistence(timeout: 60), "\(fixture): the chat screen")
        let (_, topo) = try ChatReading.wait(app, "reporting the transcript's frame") { _, topo in
            topo.visibleRect != nil && topo.wellRect != nil
        }
        let offset = try XCTUnwrap(ChatReading.offset(topo, mic: mic), "\(fixture): no well in the report")
        let transcript = try XCTUnwrap(topo.visibleRect).offsetBy(dx: offset.dx, dy: offset.dy)
        for text in texts {
            let frame = text.frame
            XCTAssertLessThanOrEqual(abs(frame.midY - badge.frame.midY), badge.frame.height / 2,
                                     "\(fixture): \"\(text.label)\" at \(frame) is not level with the badge at \(badge.frame)")
            XCTAssertLessThanOrEqual(frame.maxX, badge.frame.minX,
                                     "\(fixture): \"\(text.label)\" at \(frame) runs into the badge at \(badge.frame)")
            XCTAssertGreaterThanOrEqual(frame.minX, model.frame.maxX,
                                        "\(fixture): \"\(text.label)\" at \(frame) runs under the model at \(model.frame)")
            XCTAssertLessThanOrEqual(frame.maxY, transcript.minY + 0.5,
                                     "\(fixture): \"\(text.label)\" at \(frame) reaches down over the transcript at \(transcript)")
        }
    }

    private func attach(_ app: TopoApplication, _ name: String = "notices") {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Signed in with a placeholder token, past the first-run question, with nothing on the line
    /// and neither model resident, and the turn held before the model call.
    private func launch() -> TopoApplication {
        let app = TopoLaunch.app()
        app.launchEnvironment["TOPO_DEBUG_OUTBOX"] = ""
        app.launchEnvironment["TOPO_CLAUDE_SETUP_TOKEN"] = "ui-test-placeholder"
        app.launchEnvironment["TOPO_DEBUG_KEEP_SPOKEN"] = "1"
        app.launchEnvironment["TOPO_DEBUG_EAR"] = "loading"
        app.launchEnvironment["TOPO_DEBUG_VOICE"] = "loading"
        app.launchEnvironment["TOPO_DEBUG_REPLY_DELAY"] = "600"
        app.launchArguments += ["-firstRunAnswered", "YES"]
        app.launch()
        return app
    }
}
