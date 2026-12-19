import UserNotifications
import XCTest
@testable import Topo

/// A notice's buttons as they travel and as they are drawn (`NoticeButtons`), and the line a tap
/// on one writes (`NoticeTaps`).
final class NoticeButtonsTests: XCTestCase {
    private let notice = NoticeButtons(notice: "topo-ab12cd34", buttons: [
        .init(id: "ok", title: "OK"),
        .init(id: "open", title: "Open the page", foreground: true),
        .init(id: "lights", title: "Lights off", unlock: true),
        .init(id: "no", title: "Not now", destructive: true),
    ])

    func testAPayloadReadsBackWhole() throws {
        let read = try XCTUnwrap(NoticeButtons.read(userInfo: notice.userInfo, notification: notice.notice))
        XCTAssertEqual(read, notice)
        let flagged = NoticeButtons(notice: "topo-x", buttons: [.init(id: "all", title: "All", unlock: true, destructive: true, foreground: true)])
        XCTAssertEqual(NoticeButtons.read(userInfo: flagged.userInfo, notification: "topo-x"), flagged)
    }

    /// Review Focus 11: a payload cut anywhere, as CloudKit cuts a string past 100 characters,
    /// or whose lists disagree, draws no buttons at all, never the ones before the cut.
    func testCutPayloadDrawsNoButtons() {
        let titles = notice.titles
        for end in 0..<titles.count {
            let cut = String(titles.prefix(end))
            XCTAssertNil(NoticeButtons.read(notice: notice.notice, ids: notice.ids, titles: cut, flags: notice.flags), "cut at \(end)")
            XCTAssertNil(NoticeButtons.read(notice: notice.notice, ids: nil, titles: cut, flags: notice.flags), "cut at \(end), by place")
            XCTAssertNil(NoticeButtons.read(notice: notice.notice, ids: notice.ids, titles: cut + "…", flags: notice.flags), "cut at \(end), marked")
        }
        for end in 0..<notice.ids.count {
            XCTAssertNil(NoticeButtons.read(notice: notice.notice, ids: String(notice.ids.prefix(end)), titles: titles, flags: notice.flags))
        }
        for end in 0..<notice.flags.count {
            XCTAssertNil(NoticeButtons.read(notice: notice.notice, ids: notice.ids, titles: titles, flags: String(notice.flags.prefix(end))))
        }
        // A list one short whose last end survives: the counts disagree.
        let three = NoticeButtons.list(notice.buttons.prefix(3).map(\.title))
        XCTAssertNil(NoticeButtons.read(notice: notice.notice, ids: notice.ids, titles: three, flags: notice.flags))
        // A flag that is not one of the eight.
        XCTAssertNil(NoticeButtons.read(notice: notice.notice, ids: notice.ids, titles: titles, flags: NoticeButtons.list(["a", "z", "a", "a"])))
        XCTAssertNil(NoticeButtons.read(notice: notice.notice, ids: notice.ids, titles: titles, flags: NoticeButtons.list(["a", "ab", "a", "a"])))
        // And through the payload: a notification whose payload is cut has no actions.
        var info = notice.userInfo
        var payload = info[NoticeButtons.userInfoKey] as! [String: Any]
        payload["titles"] = String(titles.dropLast())
        info[NoticeButtons.userInfoKey] = payload
        XCTAssertNil(NoticeButtons.read(userInfo: info, notification: notice.notice))
    }

    /// A payload is the notice's own: one naming another notice, or none, names no buttons, and
    /// neither does one holding a fifth button, an id twice, or an id or title the tool refuses.
    func testAPayloadNamesItsOwnNoticeAndNoMore() {
        XCTAssertNil(NoticeButtons.read(userInfo: notice.userInfo, notification: "topo-other"))
        XCTAssertNil(NoticeButtons.read(userInfo: [:], notification: notice.notice))
        let five = (1...5).map { NoticeButtons.Button(id: "b\($0)", title: "B\($0)") }
        XCTAssertNil(NoticeButtons.read(userInfo: NoticeButtons(notice: "topo-x", buttons: five).userInfo, notification: "topo-x"))
        let twice = [NoticeButtons.Button(id: "ok", title: "OK"), .init(id: "ok", title: "Yes")]
        XCTAssertNil(NoticeButtons.read(userInfo: NoticeButtons(notice: "topo-x", buttons: twice).userInfo, notification: "topo-x"))
        for bad in [NoticeButtons.Button(id: "Ok", title: "OK"), .init(id: "a.b", title: "OK"), .init(id: "", title: "OK"),
                    .init(id: String(repeating: "a", count: 17), title: "OK"), .init(id: "ok", title: ""),
                    .init(id: "ok", title: String(repeating: "x", count: 33)), .init(id: "ok", title: "two\nlines")] {
            XCTAssertNotNil(NoticeButtons.refusal([bad]), "\(bad)")
            XCTAssertNil(NoticeButtons.read(userInfo: NoticeButtons(notice: "topo-x", buttons: [bad]).userInfo, notification: "topo-x"), "\(bad)")
        }
        XCTAssertNil(NoticeButtons.refusal([.init(id: String(repeating: "a", count: 16), title: String(repeating: "x", count: 32))]))
    }

    /// Ids left out name the buttons by their place, as a hub notice's push will.
    func testIDsLeftOutNameButtonsByPlace() throws {
        let read = try XCTUnwrap(NoticeButtons.read(notice: "hub-1", ids: nil, titles: notice.titles, flags: notice.flags))
        XCTAssertEqual(read.buttons.map(\.id), ["1", "2", "3", "4"])
        XCTAssertEqual(read.buttons.map(\.title), notice.buttons.map(\.title))
    }

    /// Review Focus 11: the watch draws no button that opens something; the phone draws all.
    func testWatchDrawsNoForegroundButton() {
        let watch = notice.actions(on: .watch)
        XCTAssertEqual(watch.map(\.identifier), ["topo-ab12cd34.ok", "topo-ab12cd34.lights", "topo-ab12cd34.no"])
        XCTAssertTrue(watch.allSatisfy { !$0.options.contains(.foreground) })
        let phone = notice.actions(on: .phone)
        XCTAssertEqual(phone.map(\.identifier), ["topo-ab12cd34.ok", "topo-ab12cd34.open", "topo-ab12cd34.lights", "topo-ab12cd34.no"])
        XCTAssertEqual(phone.map(\.title), ["OK", "Open the page", "Lights off", "Not now"])
        XCTAssertEqual(phone.map(\.options), [[], [.foreground], [.authenticationRequired], [.destructive]])
    }

    func testTheCategoryCarriesNoActionsAndHandsOnADismissal() {
        let category = NoticeButtons.registeredCategory()
        XCTAssertEqual(category.identifier, "topo.notice")
        XCTAssertTrue(category.actions.isEmpty)
        XCTAssertTrue(category.options.contains(.customDismissAction))
    }

    /// An action's identifier names its button on its own notice only.
    func testAnIdentifierNamesItsButtonOnItsNotice() {
        XCTAssertEqual(notice.button(identifier: "topo-ab12cd34.lights")?.id, "lights")
        XCTAssertNil(notice.button(identifier: "topo-other.lights"))
        XCTAssertNil(notice.button(identifier: "topo-ab12cd34.maybe"))
        XCTAssertNil(notice.button(identifier: "lights"))
    }

    // MARK: The tap

    /// A button's press writes its notice, its id and `tapped`; a dismissal writes `dismissed`;
    /// neither carries the title or the body. A tap on the notification itself, and any other
    /// category's response, write nothing.
    func testATapWritesOneLineWithNoWords() {
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        let info = notice.userInfo
        let pressed = NoticeTaps.line(category: "topo.notice", notification: notice.notice, action: "topo-ab12cd34.no", userInfo: info, at: at)
        XCTAssertEqual(pressed, SurfaceStore.NoticeTap(time: at, notice: notice.notice, button: "no", kind: "answer", status: "tapped"))
        let dismissed = NoticeTaps.line(category: "topo.notice", notification: notice.notice, action: UNNotificationDismissActionIdentifier,
                                        userInfo: info, at: at)
        XCTAssertEqual(dismissed, SurfaceStore.NoticeTap(time: at, notice: notice.notice, button: nil, kind: "dismiss", status: "dismissed"))
        let stranger = NoticeTaps.line(category: "topo.notice", notification: notice.notice, action: "topo-ab12cd34.maybe", userInfo: info, at: at)
        XCTAssertEqual(stranger, SurfaceStore.NoticeTap(time: at, notice: notice.notice, button: nil, kind: "answer", status: "unknown"))
        XCTAssertNil(NoticeTaps.line(category: "topo.notice", notification: notice.notice, action: UNNotificationDefaultActionIdentifier,
                                     userInfo: info, at: at))
        XCTAssertNil(NoticeTaps.line(category: "", notification: notice.notice, action: "topo-ab12cd34.no", userInfo: info, at: at))
    }

    /// The notices' taps are a ring of their own beside the widgets': 55 of them keep their last 50
    /// and leave a widget's tap and its outcome as they were.
    func testNoticeTapsAreARingOfTheirOwn() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("notice-taps-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = SurfaceStore(folder: folder)
        let widget = SurfaceStore.Tap(time: Date(timeIntervalSince1970: 0), slot: "demo", id: "go", revision: 3, kind: "run", status: "1")
        try store.appendTap(widget)
        for index in 0..<(SurfaceStore.tapsKept + 5) {
            try store.appendNoticeTap(.init(time: Date(timeIntervalSince1970: Double(index)), notice: "topo-\(index)", button: "ok",
                                            kind: "answer", status: "tapped"))
        }
        XCTAssertNotEqual(store.noticeTapsURL, store.tapsURL)
        XCTAssertEqual(store.noticeTaps().count, SurfaceStore.tapsKept)
        XCTAssertEqual(store.noticeTaps().first?.notice, "topo-5")
        XCTAssertEqual(store.noticeTaps().last?.notice, "topo-\(SurfaceStore.tapsKept + 4)")
        XCTAssertEqual(store.taps(), [widget])
        XCTAssertEqual(store.failed(slot: "demo", revision: 3), ["go"])
        try store.appendTap(widget)
        XCTAssertEqual(store.noticeTaps().count, SurfaceStore.tapsKept)
    }

    /// A title may hold an emoji made with a joiner (a format character); a control character is
    /// refused.
    func testATitleTakesAJoinedEmojiAndNoControlCharacter() {
        XCTAssertNil(NoticeButtons.refusal([.init(id: "fam", title: "👨‍👩‍👧 home")]))
        XCTAssertNotNil(NoticeButtons.refusal([.init(id: "tab", title: "a\tb")]))
        XCTAssertNotNil(NoticeButtons.refusal([.init(id: "sep", title: "a\u{1F}b")]))
    }

    // MARK: Where the buttons are set

    /// The source of the two places a notice's buttons are set, read as it stands: the phone's
    /// extension sets them for the phone and has no action handler of its own (one would take the
    /// tap from the app, and the extension is in no suite's reach), and the watch's controller
    /// sets them for the watch.
    func testTheExtensionHandsTheTapOnAndTheWatchDrawsForTheWatch() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let notice = root.appendingPathComponent("Apps/Notice")
        let files = try FileManager.default.contentsOfDirectory(atPath: notice.path).filter { $0.hasSuffix(".swift") }
        XCTAssertFalse(files.isEmpty, "no Swift read from \(notice.path)")
        let source = try files.map { try String(contentsOf: notice.appendingPathComponent($0), encoding: .utf8) }.joined()
        XCTAssertTrue(source.contains("NoticeButtons.actions(for: notification, on: .phone)"))
        XCTAssertFalse(source.contains("completionHandler"), "the extension handles an action itself")
        XCTAssertFalse(source.contains("UNNotificationResponse"), "the extension handles an action itself")
        let watch = try String(contentsOf: root.appendingPathComponent("Apps/TopoWatch/NoticeController.swift"), encoding: .utf8)
        XCTAssertTrue(watch.contains("NoticeButtons.actions(for: notification, on: .watch)"))
    }

    /// The app takes a notice's response on the main actor, writes its one tap line and answers it
    /// there: UIKit traps a response's completion called off the main thread, which the
    /// `nonisolated` `async` form does, so a press would end Topo in the background with no tap
    /// written. Pinned at the source, since only a pressed notification reaches the method.
    func testTheAppAnswersAResponseOnTheMainActor() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Apps/Topo/TopoAppDelegate.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("""
            @MainActor
                func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
                    defer { completionHandler() }
                    let request = response.notification.request
                    guard let tap = NoticeTaps.line(category: request.content.categoryIdentifier, notification: request.identifier,
                                                    action: response.actionIdentifier, userInfo: request.content.userInfo, at: Date()) else { return }
            """), "the response is not taken and answered on the main actor")
        // The one tap line is written in that same body, and a write that fails is said, not dropped.
        XCTAssertTrue(source.contains("do { try store.appendNoticeTap(tap) } catch {"), "the tap line is not written there")
        XCTAssertFalse(source.contains("try? SurfaceStore.shared()?.appendNoticeTap"), "a tap line that fails is dropped unsaid")
        XCTAssertFalse(source.contains("didReceive response: UNNotificationResponse) async"), "the async form answers off the main thread")
    }
}
