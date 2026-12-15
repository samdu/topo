import Foundation

/// The one answer a notice gets (`topo notify` with buttons, `docs/plans/notifications.md`): one
/// record per notice, `notice-answer/<notice>`, created once by whoever answers first — a tap, the
/// asker's withdrawal, or the first reader after the notice's expiry — and changed afterwards only
/// by a compare-and-set on the read it follows, to mark it done and then to write what the doing
/// came to.
///
/// The record carries ids, times and a status, never words: a notice's title, detail and its
/// buttons' titles stay with whoever sent it.
public struct NoticeAnswer: Sendable, Equatable {
    public static let recordType = "NoticeAnswer"
    public static func recordID(notice: String) -> RecordID { RecordID("notice-answer/" + notice) }

    /// How the notice was answered.
    public enum Outcome: String, Sendable, CaseIterable {
        /// A button was tapped in time: `button` is the one tapped.
        case answered
        /// The asker took the notice back before anyone answered it. No button.
        case withdrawn
        /// Nobody answered by the notice's expiry: `button` is the default the asker named, and
        /// nobody does its action, since nobody pressed it.
        case expired
        /// A tap whose doer came to it past the window for acting: `button` is the one tapped, and
        /// nothing was done. Only ever written by `NoticeAnswers.markDone(late: true)`.
        case late
    }

    /// The notice's id, the notification's own (`topo-…` on the phone, `hub-…` on the hub).
    public var notice: String
    public var outcome: Outcome
    /// The asker's id for the button the answer is (`ok`), nil for a withdrawal.
    public var button: String?
    /// The device that sent the notice, which does what its buttons say.
    public var sender: DeviceID
    /// The device that created the record: where the tap was handled, or who withdrew or expired it.
    public var device: DeviceID
    /// When the answer was given: the tap's own time, never a retry's.
    public var at: Date
    /// Minted once for the answer and kept with it until the create is settled, so a create that
    /// ran out but landed is known as this answer's own (`NoticeAnswers.create`).
    public var nonce: String
    /// Whether the sender has taken the answer up. A withdrawal and an expiry are created done:
    /// there is nothing to do for either.
    public var done: Bool
    /// Minted by the doer once for its doing and kept across its retries, written with the done
    /// mark, so a mark that ran out but landed is known as that doer's own (`NoticeAnswers.markDone`).
    /// Nil until a doer marks it, and on a withdrawal or an expiry, which nobody does.
    public var marker: String?
    /// What doing the button came to, written once it is done: an exit (`0`, `1`, a `run`'s
    /// status) or one of `namedStatuses`; never words. Nil while not done, and on a done answer
    /// whose doing has not said, which a reader says as not confirmed.
    public var status: String?
    var changeTag: String?

    /// The statuses that are not an exit, as written today. A reader takes any lowercase token
    /// (`isStatus`), so a status a later build names does not take the record down on this one.
    public static let namedStatuses: Set<String> = ["needs-permission"]
    /// The longest notice id and button id a record carries.
    public static let noticeLimit = 64
    public static let buttonLimit = 16

    public init(notice: String, outcome: Outcome, button: String?, sender: DeviceID, device: DeviceID,
                at: Date, nonce: String = UUID().uuidString.lowercased()) {
        self.notice = notice
        self.outcome = outcome
        self.button = button
        self.sender = sender
        self.device = device
        self.at = at
        self.nonce = nonce
        self.done = outcome == .withdrawn || outcome == .expired
    }

    /// A tap of `button`.
    public static func tap(_ button: String, on notice: String, sentBy sender: DeviceID, from device: DeviceID,
                           at: Date, nonce: String = UUID().uuidString.lowercased()) -> NoticeAnswer {
        NoticeAnswer(notice: notice, outcome: .answered, button: button, sender: sender, device: device, at: at, nonce: nonce)
    }

    /// The asker's withdrawal.
    public static func withdrawal(of notice: String, sentBy sender: DeviceID, from device: DeviceID, at: Date,
                                  nonce: String = UUID().uuidString.lowercased()) -> NoticeAnswer {
        NoticeAnswer(notice: notice, outcome: .withdrawn, button: nil, sender: sender, device: device, at: at, nonce: nonce)
    }

    /// The default `button`, given for a notice nobody answered by its expiry.
    public static func expiry(of notice: String, to button: String, sentBy sender: DeviceID, from device: DeviceID,
                              at: Date, nonce: String = UUID().uuidString.lowercased()) -> NoticeAnswer {
        NoticeAnswer(notice: notice, outcome: .expired, button: button, sender: sender, device: device, at: at, nonce: nonce)
    }

    /// The answer a record holds, or nil for one that does not read as an answer: of another type,
    /// under a name that is not its notice's, with an id, an outcome or a status out of shape, a
    /// withdrawal with a button, any other outcome without one, a marker or a status on an
    /// answer not done, or an optional field present as anything but a string.
    public init?(record: Record) {
        guard record.type == Self.recordType,
              let notice = record.string("notice"), Self.isNoticeID(notice), record.id == Self.recordID(notice: notice),
              let outcome = record.string("outcome").flatMap(Outcome.init(rawValue:)),
              let sender = record.string("sender"), !sender.isEmpty,
              let device = record.string("device"), !device.isEmpty,
              let at = record.date("at"),
              let nonce = record.string("nonce"), !nonce.isEmpty,
              let done = record.int("done"), done == 0 || done == 1 else { return nil }
        // An optional field is absent or a string: one of another type is out of shape, not absent.
        for field in ["button", "status", "marker"] where record[field] != nil && record.string(field) == nil { return nil }
        let button = record.string("button")
        if let button { guard Self.isButtonID(button) else { return nil } }
        guard (outcome == .withdrawn) == (button == nil) else { return nil }
        let status = record.string("status")
        if let status { guard done == 1, Self.isStatus(status) else { return nil } }
        let marker = record.string("marker")
        if let marker { guard done == 1, !marker.isEmpty else { return nil } }
        self.notice = notice
        self.outcome = outcome
        self.button = button
        self.sender = DeviceID(sender)
        self.device = DeviceID(device)
        self.at = at
        self.nonce = nonce
        self.done = done == 1
        self.status = status
        self.marker = marker
        self.changeTag = record.changeTag
    }

    public var record: Record {
        var fields: [String: FieldValue] = [
            "notice": .string(notice), "outcome": .string(outcome.rawValue),
            "sender": .string(sender.rawValue), "device": .string(device.rawValue),
            "at": .date(at), "nonce": .string(nonce), "done": .int(done ? 1 : 0),
            // What the hub's push subscription asks about (`sequence > 0`, as a tool call's does).
            "sequence": .int(1),
        ]
        if let button { fields["button"] = .string(button) }
        if let status { fields["status"] = .string(status) }
        if let marker { fields["marker"] = .string(marker) }
        return Record(type: Self.recordType, id: Self.recordID(notice: notice), fields: fields, changeTag: changeTag)
    }

    /// A notice's id: lowercase letters, digits and dashes, up to `noticeLimit`, judged as a
    /// share's nonce is (`AttachmentLine.isNonce`).
    public static func isNoticeID(_ id: String) -> Bool {
        AttachmentLine.isNonce(Substring(id))
    }

    /// A button's id: a lowercase word, letters, digits, dashes and underscores, up to `buttonLimit`.
    public static func isButtonID(_ id: String) -> Bool {
        (1...buttonLimit).contains(id.count)
            && id.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" || $0 == "_" }
    }

    /// An exit, `-` and up to ten digits, or a named status: a lowercase token of letters and
    /// dashes, up to 24 (`needs-permission`). Never words.
    public static func isStatus(_ status: String) -> Bool {
        if (1...24).contains(status.count), status.first != "-",
           status.unicodeScalars.allSatisfy({ ("a"..."z").contains($0) || $0 == "-" }) { return true }
        let digits = status.hasPrefix("-") ? status.dropFirst() : Substring(status)
        return (1...10).contains(digits.count) && digits.unicodeScalars.allSatisfy { ("0"..."9").contains($0) }
    }
}

/// The store side of `NoticeAnswer`: the create, the read, the done mark and the status, each a
/// compare-and-set against the record as last read.
public enum NoticeAnswers {
    public enum Failure: Error, Equatable, Sendable {
        /// The record under the notice's name does not read as an answer: nothing can be judged
        /// over it, and nothing is written over it.
        case unreadable(RecordID)
        /// The answer was made by another create than the one handed in (its nonce is not the
        /// record's): a caller may only mark or write over its own read.
        case notThisAnswer(RecordID)
        /// A status that is neither an exit nor a named one, or one for an answer not done.
        case badStatus
        /// The record kept moving under three writes in a row.
        case contended(RecordID)
        /// An answer that is not a fresh one the reader takes, so it is not written: a notice or
        /// button id out of shape, an outcome without its button, a `late` outcome, a status or a
        /// marker, or a done mark other than its outcome's.
        case malformed
    }

    public enum Created: Equatable, Sendable {
        /// This answer is the notice's: the record now standing carries its nonce, whether this
        /// create made it or an earlier one of the same answer that ran out had landed.
        case won(NoticeAnswer)
        /// Another answer was there first: a tap, a withdrawal or an expiry with another nonce.
        /// It is the notice's answer, and this one is not.
        case taken(NoticeAnswer)
    }

    /// Creates `answer`'s record, create-only. The first create for a notice wins and every later
    /// one is `taken`, with the winner. A record already there with this answer's own nonce is
    /// this answer's (a retry of a create that ran out but landed) and is `won`. A create that
    /// throws `unavailable` may still have landed, and is sent again with the same nonce. An answer
    /// that is not a fresh one (`Failure.malformed`) is refused with nothing written.
    public static func create(_ answer: NoticeAnswer, in database: any RecordDatabase) async throws -> Created {
        var fresh = answer
        fresh.changeTag = nil
        guard fresh.outcome != .late, fresh.status == nil, fresh.marker == nil,
              fresh.done == (fresh.outcome == .withdrawn || fresh.outcome == .expired),
              NoticeAnswer(record: fresh.record) != nil else { throw Failure.malformed }
        do {
            let saved = try await database.save(fresh.record)
            guard let made = NoticeAnswer(record: saved) else { throw Failure.unreadable(saved.id) }
            return .won(made)
        } catch RecordDatabaseError.serverRecordChanged(let id, let server) {
            guard let standing = NoticeAnswer(record: server) else { throw Failure.unreadable(id) }
            return standing.nonce == answer.nonce ? .won(standing) : .taken(standing)
        }
    }

    /// The notice's answer, read by its name: nil when it has none yet. Throws `unreadable` for
    /// a record that does not read as one, and as the store does when it cannot be asked.
    public static func answer(to notice: String, in database: any RecordDatabase) async throws -> NoticeAnswer? {
        let id = NoticeAnswer.recordID(notice: notice)
        guard let record = try await database.fetch(id) else { return nil }
        guard let answer = NoticeAnswer(record: record), answer.notice == notice else { throw Failure.unreadable(id) }
        return answer
    }

    public enum Marked: Equatable, Sendable {
        /// This call marked it done: its caller is the one doer, and does the button's action
        /// (or, `late`, does nothing).
        case marked(NoticeAnswer)
        /// It was done already, by another doer (another `marker`), or it is a withdrawal or an
        /// expiry: nothing is to be done.
        case alreadyDone(NoticeAnswer)
    }

    /// Marks the answer done under `marker`, over the read it was handed, before its action is
    /// done: the one doer is the call that answers `marked`. The doer mints `marker` once for its
    /// doing and hands the same one to every retry, so a mark that ran out but landed answers
    /// `marked` to that retry, and to no other doer. `late` marks a tap that came to its doer
    /// past the window as `late` rather than done as answered; it is done either way. A refused
    /// tag is judged over the record the refusal carries, at most three times.
    public static func markDone(_ answer: NoticeAnswer, by marker: String, late: Bool = false,
                                in database: any RecordDatabase) async throws -> Marked {
        precondition(!marker.isEmpty, "a done mark needs a marker")
        var current = answer
        for _ in 0..<3 {
            if current.done { return current.marker == marker ? .marked(current) : .alreadyDone(current) }
            var marking = current
            marking.done = true
            marking.marker = marker
            if late, marking.outcome == .answered { marking.outcome = .late }
            do {
                let saved = try await database.save(marking.record)
                guard let made = NoticeAnswer(record: saved) else { throw Failure.unreadable(saved.id) }
                return .marked(made)
            } catch RecordDatabaseError.serverRecordChanged(let id, let server) {
                guard let standing = NoticeAnswer(record: server) else { throw Failure.unreadable(id) }
                guard standing.nonce == answer.nonce else { throw Failure.notThisAnswer(id) }
                current = standing
            }
        }
        throw Failure.contended(answer.record.id)
    }

    /// Writes what doing a done answer came to, over the read it was handed (the `marked` answer).
    /// The doer is the only writer of a done answer, so a refused tag is not tried again: it is
    /// thrown as the store threw it.
    public static func record(status: String, on answer: NoticeAnswer,
                              in database: any RecordDatabase) async throws -> NoticeAnswer {
        guard answer.done, NoticeAnswer.isStatus(status) else { throw Failure.badStatus }
        var said = answer
        said.status = status
        let saved = try await database.save(said.record)
        guard let made = NoticeAnswer(record: saved) else { throw Failure.unreadable(saved.id) }
        return made
    }

    /// Every answer given at or after `since`, newest first, read from the zone's feed (no index).
    /// A record that does not read as an answer is left out.
    public static func answers(since: Date, in database: any RecordDatabase) async throws -> [NoticeAnswer] {
        try await database.records(ofType: NoticeAnswer.recordType)
            .compactMap(NoticeAnswer.init(record:))
            .filter { $0.at >= since }
            .sorted { ($0.at, $0.notice) > ($1.at, $1.notice) }
    }
}
