import Foundation
#if os(iOS) || os(watchOS)
import UserNotifications
#endif

/// A notice's buttons as they travel with its notification (`docs/plans/notifications.md`): their
/// ids, titles and flags, and never what a button does. The phone's tool writes them, and the
/// phone's content extension and the watch's notification controller draw them; every notice
/// shares the one category, `topo.notice`, which carries no actions of its own, so a notification
/// shows the buttons its own payload names and no others.
///
/// A payload is read whole or not at all. Each list is written item by item with every item ended
/// by `separator`, which no id or title can hold, so a list cut short anywhere (CloudKit cuts a
/// desired key past 100 characters) has lost its last end and is refused, and the three lists have
/// to agree on the count, so a list cut at an item's end is refused by the count. A payload
/// refused draws no buttons.
struct NoticeButtons: Sendable, Equatable {
    struct Button: Sendable, Equatable {
        var id: String
        var title: String
        /// The system's unlock before the tap is handed over (`.authenticationRequired`).
        var unlock = false
        var destructive = false
        /// Opens something, so it is handled where it was tapped: the phone draws it, the watch
        /// leaves it out.
        var foreground = false
    }

    /// The notice: the notification's own id, `topo-…` on the phone.
    var notice: String
    var buttons: [Button]

    static let category = "topo.notice"
    static let most = 4
    static let idLimit = 16
    static let titleLimit = 32
    /// Ends every item of every list (U+001F, the unit separator); a title or an id cannot hold it.
    static let separator: Character = "\u{1F}"
    /// The key the phone's payload sits under in a notification's `userInfo`.
    static let userInfoKey = "topo.notice"

    /// A button's id: a lowercase word of letters and digits, never a `.`, which is what parts the
    /// notice from the button in an action's identifier.
    static func isID(_ id: String) -> Bool {
        (1...idLimit).contains(id.count) && id.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) }
    }

    /// A title: 1 to 32 characters, none of them a control character (Unicode's Cc: the separator
    /// and a line break among them). A format character, the joiner an emoji is made with, is a
    /// title's like any other.
    static func isTitle(_ title: String) -> Bool {
        (1...titleLimit).contains(title.count) && !title.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }

    /// A notice id: what the notification's identifier and every action's start with.
    static func isNotice(_ notice: String) -> Bool {
        !notice.isEmpty && notice.count <= 64 && !notice.contains(".") && !notice.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }

    /// Why these buttons cannot travel, or nil when they can: one to four, each id and title as
    /// above, no id twice.
    static func refusal(_ buttons: [Button]) -> String? {
        guard (1...most).contains(buttons.count) else { return "a notice has 1 to \(most) buttons, not \(buttons.count)" }
        for button in buttons {
            guard isID(button.id) else { return "a button's id is 1 to \(idLimit) lowercase letters and digits, not \(button.id)" }
            guard isTitle(button.title) else { return "button \(button.id)'s title is 1 to \(titleLimit) characters on one line" }
        }
        guard Set(buttons.map(\.id)).count == buttons.count else { return "two buttons have one id" }
        return nil
    }

    // MARK: The lists

    /// Each button's flags as one character: `a` plus unlock 1, destructive 2, foreground 4.
    static func flag(_ button: Button) -> Character {
        let bits = (button.unlock ? 1 : 0) | (button.destructive ? 2 : 0) | (button.foreground ? 4 : 0)
        return Character(UnicodeScalar(UInt8(ascii: "a") + UInt8(bits)))
    }

    static func list(_ items: [String]) -> String { items.map { $0 + String(separator) }.joined() }

    /// The items of a list each ended by the separator, or nil where the last end is missing.
    static func items(_ list: String) -> [String]? {
        guard list.last == separator else { return nil }
        return list.dropLast().split(separator: separator, omittingEmptySubsequences: false).map(String.init)
    }

    var ids: String { Self.list(buttons.map(\.id)) }
    var titles: String { Self.list(buttons.map(\.title)) }
    var flags: String { Self.list(buttons.map { String(Self.flag($0)) }) }

    /// The buttons a payload's lists name, or nil for a payload not whole. `ids` absent names the
    /// buttons by their place, `1` to `4`.
    static func read(notice: String, ids: String?, titles: String, flags: String) -> NoticeButtons? {
        guard isNotice(notice), let titleItems = items(titles), let flagItems = items(flags),
              titleItems.count == flagItems.count else { return nil }
        let idItems = ids.map(items) ?? titleItems.indices.map { String($0 + 1) }
        guard let idItems, idItems.count == titleItems.count else { return nil }
        var buttons: [Button] = []
        for (index, id) in idItems.enumerated() {
            guard flagItems[index].count == 1, let scalar = flagItems[index].unicodeScalars.first,
                  ("a"..."h").contains(scalar) else { return nil }
            let bits = Int(scalar.value - UnicodeScalar("a").value)
            buttons.append(Button(id: id, title: titleItems[index], unlock: bits & 1 != 0, destructive: bits & 2 != 0, foreground: bits & 4 != 0))
        }
        guard refusal(buttons) == nil else { return nil }
        return NoticeButtons(notice: notice, buttons: buttons)
    }

    // MARK: The phone's payload

    /// What a phone notice's notification carries in its `userInfo`.
    var userInfo: [String: Any] {
        [Self.userInfoKey: ["id": notice, "ids": ids, "titles": titles, "flags": flags]]
    }

    /// The buttons a phone notice's `userInfo` names, or nil where it names none whole. The notice
    /// is the notification's own identifier, so a payload copied onto another names nothing.
    static func read(userInfo: [AnyHashable: Any], notification: String) -> NoticeButtons? {
        guard let payload = userInfo[userInfoKey] as? [String: Any], payload["id"] as? String == notification,
              let ids = payload["ids"] as? String, let titles = payload["titles"] as? String,
              let flags = payload["flags"] as? String else { return nil }
        return read(notice: notification, ids: ids, titles: titles, flags: flags)
    }

    // MARK: Where they are drawn

    enum Surface { case phone, watch }

    /// The buttons drawn on a surface: the watch draws none that opens something, since a
    /// foreground action runs on the device it was tapped on.
    func drawn(on surface: Surface) -> [Button] {
        surface == .watch ? buttons.filter { !$0.foreground } : buttons
    }

    /// An action's identifier: `<notice>.<button>`, unique across every notice.
    func identifier(_ button: Button) -> String { notice + "." + button.id }

    /// The button an action's identifier names on this notice, or nil.
    /// A notice's buttons are held out of every build: a press on the watch reaches nothing yet
    /// (#967), so a button there is an answer silently lost. `topo notify` refuses `--action` and
    /// `--unlock` while this is true.
    static let held = true

    func button(identifier: String) -> Button? {
        guard let dot = identifier.lastIndex(of: "."), identifier[..<dot] == notice else { return nil }
        let id = identifier[identifier.index(after: dot)...]
        return buttons.first { $0.id == id }
    }

    #if os(iOS) || os(watchOS)
    /// `topo.notice`, registered at launch by the phone and the watch apps: no actions of its own,
    /// and a dismissal handed to the app.
    static func registeredCategory() -> UNNotificationCategory {
        UNNotificationCategory(identifier: category, actions: [], intentIdentifiers: [], options: [.customDismissAction])
    }

    /// The actions a surface sets on the notification: every one a background action but a
    /// foreground button's.
    func actions(on surface: Surface) -> [UNNotificationAction] {
        drawn(on: surface).map { button in
            var options: UNNotificationActionOptions = []
            if button.unlock { options.insert(.authenticationRequired) }
            if button.destructive { options.insert(.destructive) }
            if button.foreground { options.insert(.foreground) }
            return UNNotificationAction(identifier: identifier(button), title: button.title, options: options)
        }
    }

    /// The actions for a notification: its payload's, drawn on `surface`, or none where the
    /// payload is not whole.
    static func actions(for notification: UNNotification, on surface: Surface) -> [UNNotificationAction] {
        read(userInfo: notification.request.content.userInfo, notification: notification.request.identifier)?.actions(on: surface) ?? []
    }
    #endif
}
