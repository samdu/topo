import Foundation

/// One `topo activity update` or `end` a hub leaves for the phone that runs the activity, applied
/// when iOS next wakes Topo there: the record `activity-post/<activity id>`, written over by each
/// post, so the phone reads the latest state however many pushes the system dropped.
///
/// It is a `ToolCall` under a name of its own. The fields are a call's, the type is in every
/// environment's schema, and the silent subscription every signed-in phone has on it
/// (`tool-call-moved`, `sequence > 0`) is the push. A `RemoteCall` is a conversation: one slot a
/// device, claimed within seconds or cancelled. A post waits as long as the activity can live, is
/// answered or not, and raises no alert.
public struct ActivityPost: Sendable, Equatable {
    public static let prefix = "activity-post/"
    /// As long as the system shows an activity at all.
    public static let life: TimeInterval = 12 * 3600

    public static func recordID(for activity: String) -> RecordID { RecordID(prefix + activity) }

    /// What a post asks for, as the phone's `topo activity` takes it.
    public enum Ask: Sendable, Equatable {
        /// `update ID JSON`.
        case update(json: String)
        /// `end ID [--dismiss WORD] [JSON]`.
        case end(dismiss: String?, json: String?)

        /// The document it carries.
        public var json: String? {
            switch self {
            case .update(let json): json
            case .end(_, let json): json
            }
        }

        /// The call's words, the tool's name first.
        public func argv(_ activity: String) -> [String] {
            switch self {
            case .update(let json): ["activity", "update", activity, json]
            case .end(let dismiss, let json):
                ["activity", "end", activity] + (dismiss.map { ["--dismiss", $0] } ?? []) + (json.map { [$0] } ?? [])
            }
        }

        /// Read back only when it is an update or an end of `activity`, and nothing else: any
        /// writer of the private database can write the record.
        init?(argv: [String], for activity: String) {
            guard argv.count >= 3, argv[0] == "activity", argv[2] == activity else { return nil }
            var rest = Array(argv.dropFirst(3))
            switch argv[1] {
            case "update":
                guard rest.count == 1 else { return nil }
                self = .update(json: rest[0])
            case "end":
                var dismiss: String?
                if rest.first == "--dismiss" {
                    guard rest.count >= 2 else { return nil }
                    dismiss = rest[1]
                    rest.removeFirst(2)
                }
                guard rest.count <= 1 else { return nil }
                self = .end(dismiss: dismiss, json: rest.first)
            default: return nil
            }
        }

        /// This ask over one the phone has not applied: what its document carries replaces, field
        /// by field, and the rest of the waiting one's stands, as an update stands over a state.
        func over(_ waiting: Ask) -> Ask {
            let json = Self.merged(self.json, over: waiting.json)
            switch self {
            case .update(let own): return .update(json: json ?? own)
            case .end(let dismiss, _): return .end(dismiss: dismiss, json: json)
            }
        }

        static func merged(_ later: String?, over earlier: String?) -> String? {
            guard let earlier else { return later }
            guard let later else { return earlier }
            guard let under = (try? JSONSerialization.jsonObject(with: Data(earlier.utf8))) as? [String: Any],
                  let over = (try? JSONSerialization.jsonObject(with: Data(later.utf8))) as? [String: Any],
                  let data = try? JSONSerialization.data(withJSONObject: under.merging(over) { _, new in new },
                                                         options: [.sortedKeys, .withoutEscapingSlashes]) else { return later }
            return String(decoding: data, as: UTF8.self)
        }
    }

    /// This post's own name, new each time.
    public var id: String
    public var activity: String
    public var caller: DeviceID
    public var ask: Ask
    /// The phone has run it; `status` and `text` are its tool's answer.
    public var applied = false
    public var status: Int64?
    public var text: String?
    public var evidence: String?
    public var postedAt: Date
    var changeTag: String?

    public init(id: String = UUID().uuidString.lowercased(), activity: String, caller: DeviceID, ask: Ask, postedAt: Date = Date()) {
        self.id = id
        self.activity = activity
        self.caller = caller
        self.ask = ask
        self.postedAt = postedAt
    }

    public init?(record: Record) {
        guard record.type == RemoteCall.recordType, record.id.name.hasPrefix(Self.prefix),
              let id = record.string("call"), let caller = record.string("caller"),
              let argv = record.strings("argv"), let state = record.string("state"),
              let postedAt = record.date("askedAt") else { return nil }
        let activity = String(record.id.name.dropFirst(Self.prefix.count))
        guard let ask = Ask(argv: argv, for: activity) else { return nil }
        self.id = id
        self.activity = activity
        self.caller = DeviceID(caller)
        self.ask = ask
        self.applied = state == RemoteCall.State.done.rawValue
        self.status = record.int("status")
        self.text = record.string("text")
        self.evidence = record.string("evidence")
        self.postedAt = postedAt
        self.changeTag = record.changeTag
    }

    /// Only fields the deployed `ToolCall` has (`docs/cloudkit.md`): Production refuses any other.
    var record: Record {
        var fields: [String: FieldValue] = [
            "call": .string(id), "target": .string("activity"), "caller": .string(caller.rawValue),
            "argv": .strings(ask.argv(activity)),
            "state": .string((applied ? RemoteCall.State.done : .asked).rawValue),
            "askedAt": .date(postedAt), "expiresAt": .date(postedAt.addingTimeInterval(Self.life)),
            // The phone's mark is outside the subscription's `sequence > 0`, so it asks for no push:
            // the system allows an app a few an hour, and the posts want them.
            "sequence": .int(applied ? 0 : 1),
        ]
        if let status { fields["status"] = .int(status) }
        if let text { fields["text"] = .string(String(text.prefix(RemoteCall.textLimit))) }
        if let evidence { fields["evidence"] = .string(evidence) }
        return Record(type: RemoteCall.recordType, id: Self.recordID(for: activity), fields: fields, changeTag: changeTag)
    }
}

/// Both ends of an `ActivityPost`.
public enum ActivityPosts {
    public enum Failure: Error, Equatable, Sendable {
        /// An end the phone has not applied yet is waiting: nothing is posted over it.
        case ending
        /// The record moved under every try.
        case contended
    }

    static let tries = 4

    /// Writes `ask` for the phone: over one it has not applied as an update stands over a state, and
    /// alone over one it has, since what the phone's own mind changed after that is the phone's.
    public static func post(_ ask: ActivityPost.Ask, for activity: String, from caller: DeviceID,
                            in database: any RecordDatabase, now: Date = Date()) async throws -> ActivityPost {
        for _ in 0..<tries {
            let current = try await database.fetch(ActivityPost.recordID(for: activity))
            var post = ActivityPost(activity: activity, caller: caller, ask: ask, postedAt: now)
            if let waiting = current.flatMap(ActivityPost.init(record:)), !waiting.applied {
                if case .end = waiting.ask { throw Failure.ending }
                post.ask = ask.over(waiting.ask)
            }
            post.changeTag = current?.changeTag
            do {
                post.changeTag = try await database.save(post.record).changeTag
                return post
            } catch RecordDatabaseError.serverRecordChanged {
                continue
            }
        }
        throw Failure.contended
    }

    /// The post with the phone's answer, or nil when none came within `seconds`, which bound each
    /// read too: a store that does not answer holds the caller no longer than a phone that does not.
    public static func answer(to post: ActivityPost, within seconds: TimeInterval, interval: TimeInterval = 0.5,
                              in database: any RecordDatabase) async -> ActivityPost? {
        let clock = ContinuousClock(), deadline = clock.now + .seconds(seconds)
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(interval))
            let left = (deadline - clock.now) / .seconds(1)
            guard left > 0 else { return nil }
            guard let record = try? await database.answering(within: left).fetch(ActivityPost.recordID(for: post.activity)),
                  let seen = ActivityPost(record: record) else { continue }
            // Another post took its place, carrying this one's document: its answer is not this one's.
            guard seen.id == post.id else { return nil }
            if seen.applied { return seen }
        }
        return nil
    }

    /// The posts waiting for `activities`, fetched by name.
    public static func waiting(for activities: [String], in database: any RecordDatabase) async throws -> [ActivityPost] {
        guard !activities.isEmpty else { return [] }
        let found = try await database.fetch(activities.map(ActivityPost.recordID(for:)))
        return found.values.compactMap(ActivityPost.init(record:)).filter { !$0.applied }
    }

    /// The phone's mark on a post it ran. False when a newer post is in its place, which is still
    /// to be applied; a mark that did not reach the store throws.
    public static func mark(_ post: ActivityPost, status: Int64, text: String, evidence: String,
                            in database: any RecordDatabase) async throws -> Bool {
        var done = post
        done.applied = true
        done.status = status
        done.text = text
        done.evidence = evidence
        do {
            _ = try await database.save(done.record)
            return true
        } catch RecordDatabaseError.serverRecordChanged {
            return false
        }
    }

    /// Deletes what is left of activities the system can no longer be showing: their posts, and the
    /// requests to watch them.
    public static func sweep(in database: any ZoneDatabase, now: Date = Date()) async {
        guard let all = try? await database.records(ofType: RemoteCall.recordType) else { return }
        let over = expired(in: all, at: now)
        guard !over.isEmpty else { return }
        try? await database.delete(over)
    }

    /// The posts and the watch requests among `records` whose time has passed, and no call.
    public static func expired(in records: [Record], at now: Date) -> [RecordID] {
        records.filter { record in
            [ActivityPost.prefix, ActivityWatch.prefix].contains { record.id.name.hasPrefix($0) }
                && (record.date("expiresAt") ?? .distantPast) < now
        }.map(\.id)
    }
}
