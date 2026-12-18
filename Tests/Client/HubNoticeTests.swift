import CloudKit
import TopoCore
import TopoTools
import UserNotifications
import XCTest
@testable import Topo

/// A notice the hub sends (`docs/plans/notifications.md`, slice 2): what the hub's `topo notify`
/// makes of its arguments (`HubNotify`), the push the phone subscribes to (`NoticePush`), the
/// buttons read off that push (`NoticeButtons.read(hubPush:)`) and the tap line a press writes.
final class HubNoticeTests: XCTestCase {
    private let us = "\u{1F}"
    private let hub = DeviceID("mac-1")
    private let at = Date(timeIntervalSince1970: 1_800_000_000)

    /// A CloudKit query push as the system hands it over: the alert, then CloudKit's own
    /// dictionary with the subscription and the desired keys' values.
    private func push(_ fields: [String: Any], subscription: String = "notice-said") -> [AnyHashable: Any] {
        ["aps": ["alert": ["title": "Start the sprint?", "body": "Seven items"], "category": "topo.notice"],
         "ck": ["ce": 2, "cid": "iCloud.zone.hexagon.topo", "nid": "8E6C1A52-0F4B-4C5E-9E0B-2B1E1C0F7A11",
                "qry": ["af": fields, "dbs": 1, "fo": 1, "rid": "notice/hub-1a2b3c4d", "sid": subscription,
                        "zid": "Topo", "zoid": "_defaultOwner"]]]
    }

    private var fields: [String: Any] {
        ["head": "hub-1a2b3c4d\(us)\(us)\(us)", "titles": "OK\(us)Not now\(us)", "flags": "a\(us)c\(us)"]
    }

    /// The push names the notice by `head`'s first item and the buttons by their place, with their
    /// flags, so the extension and the watch set `hub-….1` and `hub-….2`.
    func testAHubPushNamesItsButtonsByPlace() throws {
        let read = try XCTUnwrap(NoticeButtons.read(hubPush: push(fields)))
        XCTAssertEqual(read.notice, "hub-1a2b3c4d")
        XCTAssertEqual(read.buttons, [.init(id: "1", title: "OK"), .init(id: "2", title: "Not now", destructive: true)])
        XCTAssertEqual(read.actions(on: .watch).map(\.identifier), ["hub-1a2b3c4d.1", "hub-1a2b3c4d.2"])
    }

    /// Another subscription's push, a list cut short, a head that is not a hub notice's or is not
    /// whole, and a field missing each name no buttons.
    func testAPushNotWholeOrNotANoticeNamesNothing() {
        XCTAssertNil(NoticeButtons.read(hubPush: push(fields, subscription: "alert-said")))
        var cut = fields
        cut["titles"] = "OK\(us)Not n"
        XCTAssertNil(NoticeButtons.read(hubPush: push(cut)))
        for head in ["topo-1a2b3c4d\(us)\(us)\(us)", "hub-1a2b3c4d\(us)", "hub-1a2b3c4d", "hub-1a2b.c4d\(us)\(us)\(us)"] {
            var bad = fields
            bad["head"] = head
            XCTAssertNil(NoticeButtons.read(hubPush: push(bad)), head)
        }
        for key in NoticeButtons.pushKeys {
            var missing = fields
            missing[key] = nil
            XCTAssertNil(NoticeButtons.read(hubPush: push(missing)), key)
        }
        XCTAssertNil(NoticeButtons.read(hubPush: ["aps": ["alert": "x"]]))
    }

    /// A press of a hub notice's button is written under the notice the push names, never the
    /// identifier the system gave the notification, with the button's place; a dismissal too.
    func testAHubNoticeTapIsNamedByItsPushNotTheNotification() {
        let info = push(fields)
        let system = "8E6C1A52-0F4B-4C5E-9E0B-2B1E1C0F7A11"
        let pressed = NoticeTaps.line(category: "topo.notice", notification: system, action: "hub-1a2b3c4d.1", userInfo: info, at: at)
        XCTAssertEqual(pressed, SurfaceStore.NoticeTap(time: at, notice: "hub-1a2b3c4d", button: "1", kind: "answer", status: "tapped"))
        let dismissed = NoticeTaps.line(category: "topo.notice", notification: system, action: UNNotificationDismissActionIdentifier,
                                        userInfo: info, at: at)
        XCTAssertEqual(dismissed, SurfaceStore.NoticeTap(time: at, notice: "hub-1a2b3c4d", button: nil, kind: "dismiss", status: "dismissed"))
        let stranger = NoticeTaps.line(category: "topo.notice", notification: system, action: "hub-other.1", userInfo: info, at: at)
        XCTAssertEqual(stranger?.status, "unknown")
    }

    /// The phone's subscription asks for a creation of a `Notice`, draws its title and body in the
    /// notices' category, and carries exactly the three keys the buttons are read from, each a
    /// field the record has.
    func testThePhoneSubscribesToTheNoticesPush() throws {
        let subscription = NoticePush.subscription()
        XCTAssertEqual(subscription.subscriptionID, "notice-said")
        XCTAssertEqual(subscription.recordType, "Notice")
        XCTAssertEqual(subscription.querySubscriptionOptions, [.firesOnRecordCreation])
        let info = try XCTUnwrap(subscription.notificationInfo)
        XCTAssertEqual(info.category, "topo.notice")
        XCTAssertEqual(info.desiredKeys, ["head", "titles", "flags"])
        XCTAssertEqual(info.titleLocalizationArgs, ["title"])
        XCTAssertEqual(info.alertLocalizationArgs, ["body"])
        XCTAssertFalse(info.shouldSendContentAvailable)
        let record = try sent(["Start the sprint?", "Seven items", "--action", "ok:OK"]).record
        for key in (info.desiredKeys ?? []) + ["title", "body"] { XCTAssertNotNil(record.string(key), key) }
    }

    private func sent(_ arguments: [String]) throws -> Notice {
        guard case let .notice(notice) = try HubNotify.parse(arguments, hub: hub, at: at, makeID: { "hub-1a2b3c4d" }) else {
            XCTFail("not a notice: \(arguments)")
            throw CancellationError()
        }
        return notice
    }

    /// Without a button the hub's notify is words, as it was; with buttons it is a notice whose
    /// lists are the buttons' and whose detail stays on the record.
    func testTheHubSendsWordsOrANotice() throws {
        XCTAssertEqual(try HubNotify.parse(["Hello"], hub: hub, at: at), .alert(title: "Topo", body: "Hello"))
        XCTAssertEqual(try HubNotify.parse(["Hi", "there"], hub: hub, at: at), .alert(title: "Hi", body: "there"))
        let notice = try sent(["Start the sprint?", "Seven items", "--detail", "One\ntwo", "--action", "ok:OK", "--action", "later:Not now", "--unlock"])
        XCTAssertEqual(notice, Notice(notice: "hub-1a2b3c4d", hub: hub, title: "Start the sprint?", body: "Seven items", detail: "One\ntwo",
                                      head: "hub-1a2b3c4d\(us)\(us)\(us)", ids: "ok\(us)later\(us)", titles: "OK\(us)Not now\(us)",
                                      flags: "b\(us)b\(us)", at: at))
        let read = try XCTUnwrap(NoticeButtons.read(hubPush: push(["head": notice.head, "titles": notice.titles, "flags": notice.flags])))
        XCTAssertEqual(read.buttons.map(\.unlock), [true, true])
        let made = try HubNotify.parse(["x", "--action", "ok:OK"], hub: hub, at: at)
        guard case let .notice(fresh) = made else { return XCTFail("\(made)") }
        XCTAssertTrue(Notice.isNotice(fresh.notice), fresh.notice)
    }

    /// What the push cannot carry is refused at the send, never cut: a fifth button, a title past
    /// 20 characters, a title or body past 100, a detail past 2,000, `--detail` or `--unlock`
    /// with no button, and `--at` or `--in`, which the hub has never had.
    func testTheHubRefusesWhatThePushCannotCarry() throws {
        let long = { (count: Int) in String(repeating: "x", count: count) }
        let refused: [[String]] = [
            ["x", "y"] + (1...5).flatMap { ["--action", "b\($0):B\($0)"] },
            ["x", "y", "--action", "ok:" + long(21)],
            ["x", "y", "--action", "ok"], ["x", "y", "--action", "OK:OK"], ["x", "y", "--action", "ok:OK", "--action", "ok:Yes"],
            [long(101), "y", "--action", "ok:OK"], ["x", long(101), "--action", "ok:OK"],
            ["x", "y", "--action", "ok:OK", "--detail", long(2_001)],
            ["x", "y", "--detail", "more"], ["x", "y", "--unlock"],
            ["x", "y", "--in", "5m"], ["x", "y", "--at", "2026-12-18T10:00"], ["x", "y", "z"], [],
        ]
        for arguments in refused {
            XCTAssertThrowsError(try HubNotify.parse(arguments, hub: hub, at: at), "\(arguments)")
        }
        let most = try sent([long(100), long(100), "--detail", long(2_000)] + (1...4).flatMap { ["--action", "b\($0):" + long(20)] })
        XCTAssertLessThanOrEqual(most.titles.count, Notice.listLimit)
        XCTAssertEqual(NoticeButtons.read(pushFields: ["head": most.head, "titles": most.titles, "flags": most.flags])?.buttons.count, 4)
    }
}
