import Foundation

/// A notice the hub sends (`docs/plans/notifications.md`, *How a notice travels*): one record a
/// notice, `notice/<notice>`, created once and never written over. Its push is an alert iCloud
/// draws from the record with no code of Topo's run (the phone's `NoticePush` subscription), so a
/// suspended or force-quit phone shows it, in the category `topo.notice`, whose buttons the phone's
/// content extension and the watch's controller set from the push's three desired keys.
///
/// The push carries `title`, `body`, `head`, `titles` and `flags`; `ids`, `detail` and the rest stay
/// on the record. The lists (`head`, `ids`, `titles`, `flags`) are the phone's `NoticeButtons`
/// lists, which this type carries as they are: it bounds their size and nothing more, and the
/// reader on each device reads them whole or not at all. It carries the notice's words, which is
/// what an alert is; never a button's action.
public struct Notice: Sendable, Equatable {
    public static let recordType = "Notice"
    public static func recordID(notice: String) -> RecordID { RecordID("notice/" + notice) }

    /// A hub notice's id starts so; a phone notice's starts `topo-`.
    public static let prefix = "hub-"
    /// A notice's title and its crumb: what a banner and a watch's short look show, chosen to
    /// leave the push well inside its 4 KB with the lists beside them, so each is bounded in
    /// characters and in UTF-8 bytes (a character can be 25 bytes).
    public static let titleLimit = 100
    public static let bodyLimit = 100
    public static let alertByteLimit = 400
    /// The longest list a desired key carries whole, in UTF-8 bytes: CloudKit may cut a desired
    /// key past 100 characters, in a unit it does not name, and bytes are the largest count of
    /// any, so a list within it is within 100 of whichever CloudKit counts.
    public static let listLimit = 100
    /// The detail is on the record alone, never in the push.
    public static let detailLimit = 2_000

    /// `hub-…`: what the notification's buttons are named by, and its answer's record.
    public var notice: String
    /// The device that sent it, and does its buttons.
    public var hub: DeviceID
    /// The alert's title and its crumb, the line or two a banner shows.
    public var title: String
    public var body: String
    /// The rest of the notice's words, on the record alone.
    public var detail: String?
    /// The push's first desired key: the notice's id, its expiry, its default's position and the
    /// hub that sent it, as one list (`NoticeButtons.head`). The expiry and the default may be
    /// empty; a later item is added at the end, and a reader takes the four it knows.
    public var head: String
    /// The asker's button ids, on the record alone: the push names a button by its position.
    public var ids: String
    /// The push's other two desired keys: the buttons' titles, and their flags.
    public var titles: String
    public var flags: String
    public var at: Date

    public init(notice: String, hub: DeviceID, title: String, body: String, detail: String? = nil,
                head: String, ids: String, titles: String, flags: String, at: Date) {
        self.notice = notice
        self.hub = hub
        self.title = title
        self.body = body
        self.detail = detail
        self.head = head
        self.ids = ids
        self.titles = titles
        self.flags = flags
        self.at = at
    }

    /// Why this notice cannot be saved, or nil when it can: each field within what the push or
    /// the record carries, and none empty that the alert or the buttons need.
    public var refusal: String? {
        guard Self.isNotice(notice) else { return "a hub notice's id is hub- and lowercase letters and digits, not \(notice)" }
        guard Self.isHub(hub.rawValue) else { return "a notice names the hub that sent it in lowercase letters, digits and dashes, up to 40" }
        // The push names the notice by `head`'s first item, so it is this record's.
        guard head.hasPrefix(notice + "\u{1F}") else { return "a notice's head begins with its own id" }
        guard (1...Self.titleLimit).contains(title.count), title.utf8.count <= Self.alertByteLimit else {
            return "a notice's title is 1 to \(Self.titleLimit) characters and \(Self.alertByteLimit) bytes"
        }
        guard (1...Self.bodyLimit).contains(body.count), body.utf8.count <= Self.alertByteLimit else {
            return "a notice's body is 1 to \(Self.bodyLimit) characters and \(Self.alertByteLimit) bytes"
        }
        if let detail { guard (1...Self.detailLimit).contains(detail.count) else { return "a notice's detail is 1 to \(Self.detailLimit) characters" } }
        for (name, list) in [("head", head), ("ids", ids), ("titles", titles), ("flags", flags)] {
            guard (1...Self.listLimit).contains(list.utf8.count) else {
                return "a notice's \(name) is 1 to \(Self.listLimit) bytes, which the push carries whole"
            }
        }
        return nil
    }

    /// A hub's device id as the push's head carries it: lowercase letters, digits and dashes, up
    /// to 40 (`mac-` and a UUID), so the head is within its 100 bytes with a notice's id, an
    /// expiry and a default beside it.
    public static func isHub(_ id: String) -> Bool {
        (1...40).contains(id.count) && id.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
    }

    /// `hub-` and 1 to 32 lowercase letters and digits.
    public static func isNotice(_ id: String) -> Bool {
        guard id.hasPrefix(prefix) else { return false }
        let rest = id.dropFirst(prefix.count)
        return (1...32).contains(rest.count) && rest.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) }
    }

    /// A record that reads as a notice, or nil for one out of shape.
    public init?(record: Record) {
        guard record.type == Self.recordType,
              let notice = record.string("notice"), record.id == Self.recordID(notice: notice),
              let hub = record.string("hub"), let title = record.string("title"), let body = record.string("body"),
              let head = record.string("head"), let ids = record.string("ids"),
              let titles = record.string("titles"), let flags = record.string("flags"),
              let at = record.date("at") else { return nil }
        if record["detail"] != nil, record.string("detail") == nil { return nil }
        self.init(notice: notice, hub: DeviceID(hub), title: title, body: body, detail: record.string("detail"),
                  head: head, ids: ids, titles: titles, flags: flags, at: at)
        guard refusal == nil else { return nil }
    }

    public var record: Record {
        var fields: [String: FieldValue] = [
            "notice": .string(notice), "hub": .string(hub.rawValue), "title": .string(title), "body": .string(body),
            "head": .string(head), "ids": .string(ids), "titles": .string(titles), "flags": .string(flags),
            "at": .date(at),
            // What the phone's push subscription asks about (`sequence > 0`, as an alert's does).
            "sequence": .int(1),
        ]
        if let detail { fields["detail"] = .string(detail) }
        return Record(type: Self.recordType, id: Self.recordID(notice: notice), fields: fields)
    }

    public enum Failure: Error, Equatable, Sendable {
        /// The notice is out of shape, and nothing was written.
        case malformed(String)
        /// A record already stands under the id: a notice is created once.
        case taken
    }

    /// Creates the record, once: a second save of the id is refused, and the first stands.
    public func save(to database: any RecordDatabase) async throws {
        if let refusal { throw Failure.malformed(refusal) }
        do {
            _ = try await database.save(record)
        } catch RecordDatabaseError.serverRecordChanged {
            throw Failure.taken
        }
    }
}
