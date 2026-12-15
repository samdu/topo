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

    /// The notices' taps are a ring of their own: they move no widget's outcome or taps, and a
    /// line holds no title.
    func testNoticeTapsAreARingOfTheirOwn() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("notice-taps-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = SurfaceStore(folder: folder)
        for index in 0..<(SurfaceStore.tapsKept + 5) {
            try store.appendNoticeTap(.init(time: Date(timeIntervalSince1970: Double(index)), notice: "topo-\(index)", button: "ok",
                                            kind: "answer", status: "tapped"))
        }
        XCTAssertEqual(store.noticeTaps().count, SurfaceStore.tapsKept)
        XCTAssertEqual(store.noticeTaps().last?.notice, "topo-\(SurfaceStore.tapsKept + 4)")
        XCTAssertTrue(store.taps().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.outcomesURL.path))
        let written = try String(contentsOf: store.noticeTapsURL, encoding: .utf8)
        XCTAssertFalse(written.contains("OK"))
    }
}
