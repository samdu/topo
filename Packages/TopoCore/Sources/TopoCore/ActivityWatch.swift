import Foundation

/// A phone's request that a hub watch the source of one polled Live Activity while the phone's Topo
/// is suspended: the record `activity-watch/<activity id>`, written when the activity starts and
/// when its `until` or its card moves, and deleted when it is over. The hub that holds the lease finds it in the
/// zone, fetches `url`, and posts what changes (`ActivityPost`).
///
/// It is a `ToolCall` under a name of its own, as a post is, with `sequence` 0: outside every
/// subscription's `sequence > 0`, so writing one pushes to nobody. It is no call and no post: the
/// readers of both refuse it by its name.
public struct ActivityWatch: Sendable, Equatable {
    public static let prefix = "activity-watch/"

    public static func recordID(for activity: String) -> RecordID { RecordID(prefix + activity) }

    public var activity: String
    /// The device that runs the activity.
    public var caller: DeviceID
    /// As the record has it: whoever fetches it judges it first.
    public var url: String
    /// When the activity is over, as the phone had it when it wrote this.
    public var until: Date?
    /// The tracker's card as the phone showed it then, in the phone's own words: what the hub
    /// compares its first fetch with.
    public var shown: String?
    public var askedAt: Date
    /// The request is over then, whatever became of the activity: nobody tells the phone's Topo,
    /// while it is suspended, that the person took one off the lock screen.
    public var expiresAt: Date

    /// `started`: when the activity began, which its life is counted from.
    public init(activity: String, caller: DeviceID, url: String, until: Date?, shown: String?, started: Date, askedAt: Date = Date()) {
        self.activity = activity
        self.caller = caller
        self.url = url
        self.until = until
        self.shown = shown
        self.askedAt = askedAt
        self.expiresAt = started.addingTimeInterval(ActivityPost.life)
    }

    public init?(record: Record) {
        guard record.type == RemoteCall.recordType, record.id.name.hasPrefix(Self.prefix),
              let caller = record.string("caller"), let argv = record.strings("argv"),
              let askedAt = record.date("askedAt"), let expiresAt = record.date("expiresAt") else { return nil }
        let activity = String(record.id.name.dropFirst(Self.prefix.count))
        guard (4...5).contains(argv.count), argv[0] == "activity", argv[1] == "watch", argv[2] == activity else { return nil }
        if argv.count == 5 {
            guard let seconds = Double(argv[4]), seconds.isFinite else { return nil }
            until = Date(timeIntervalSince1970: seconds)
        }
        self.activity = activity
        self.caller = DeviceID(caller)
        self.url = argv[3]
        self.shown = record.string("text")
        self.askedAt = askedAt
        self.expiresAt = expiresAt
    }

    /// Only fields the deployed `ToolCall` has (`docs/cloudkit.md`): Production refuses any other.
    func record(changeTag: String? = nil) -> Record {
        var fields: [String: FieldValue] = [
            "call": .string(UUID().uuidString.lowercased()), "target": .string("activity"), "caller": .string(caller.rawValue),
            "argv": .strings(["activity", "watch", activity, url] + (until.map { [String($0.timeIntervalSince1970)] } ?? [])),
            "state": .string(RemoteCall.State.asked.rawValue),
            "askedAt": .date(askedAt), "expiresAt": .date(expiresAt), "sequence": .int(0),
        ]
        if let shown, shown.count <= RemoteCall.textLimit { fields["text"] = .string(shown) }
        return Record(type: RemoteCall.recordType, id: Self.recordID(for: activity), fields: fields, changeTag: changeTag)
    }

    /// The request as `record` has it with its `until` moved, saved only over that very record. The
    /// hub's one write to it: a later `until` its mind posted, kept here before another post takes
    /// that one's place. False when the phone has written it meanwhile, whose word stands.
    public static func move(_ record: Record, until: Date, in database: any RecordDatabase) async throws -> Bool {
        guard var watch = ActivityWatch(record: record), let tag = record.changeTag else { return false }
        watch.until = until
        do {
            _ = try await database.save(watch.record(changeTag: tag))
            return true
        } catch RecordDatabaseError.serverRecordChanged {
            return false
        } catch RecordDatabaseError.unknownItem {
            return false
        }
    }

    /// Writes this over whatever request the activity has: the phone's word on it is the last.
    /// Over one that is there it takes two requests, and `mayAsk` is put before each: refused, it
    /// throws `contended`.
    public func save(in database: any RecordDatabase, mayAsk: @Sendable () async -> Bool = { true }) async throws {
        var tag: String?
        for _ in 0..<ActivityPosts.tries {
            guard await mayAsk() else { break }
            do {
                _ = try await database.save(record(changeTag: tag))
                return
            } catch RecordDatabaseError.serverRecordChanged(_, let server) {
                tag = server.changeTag
            } catch RecordDatabaseError.unknownItem {
                // Deleted since the conflict: made again.
                tag = nil
            }
        }
        throw ActivityPosts.Failure.contended
    }
}
