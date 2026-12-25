import Foundation

/// The pictures a phone draws for a hub's preview of a widget or a Live Activity (`docs/widgets.md`, *Previewing from
/// the hub*): one `Attachment` record a picture, `preview-image/<call>-<n>` with n from 1, saved
/// create-only by the phone under the call it answers, fetched by ID by the hub that asked,
/// placed in its mind's home and deleted. The hub derives every ID from its own call's id and
/// never from the call's answer, and takes a record only when its `name` is the call's and `n`
/// and its `device` is the phone the call went to. One a hub never took is let go by its sweep
/// an hour on (`retention`).
public enum PreviewImages {
    public static let prefix = "preview-image/"
    /// The most pictures one call carries: more than the surfaces a widget or an activity fills.
    public static let most = 12
    /// The most one picture may be: a PNG of a tile on the chat's column is far less.
    public static let limit = 8 * 1024 * 1024
    /// How long a picture no hub took stands before a sweep lets it go.
    public static let retention: TimeInterval = 60 * 60

    /// The record's `name`: the call's id, lowercased, and the picture's place among the call's.
    public static func name(call: String, n: Int) -> String { "\(call.lowercased())-\(n)" }

    public static func recordID(call: String, n: Int) -> RecordID { RecordID(prefix + name(call: call, n: n)) }

    public static func record(call: String, n: Int, data: Data, by device: DeviceID, at: Date = Date()) -> Record {
        Record(type: TurnAttachment.recordType, id: recordID(call: call, n: n), fields: [
            "name": .string(name(call: call, n: n)),
            "file": .assets([data]),
            "device": .string(device.rawValue),
            "at": .date(at),
        ])
    }

    public enum SaveError: Error, Equatable {
        /// n outside 1 through `most`, or a picture over `limit`.
        case refused
    }

    /// Saves the call's `n`th picture, create-only: a record already under the ID is not this
    /// call's picture to replace, and throws as the store does (`serverRecordChanged`).
    public static func save(call: String, n: Int, data: Data, by device: DeviceID, to database: any RecordDatabase) async throws {
        guard (1...most).contains(n), data.count <= limit else { throw SaveError.refused }
        _ = try await database.save([record(call: call, n: n, data: data, by: device)])
    }

    /// The call's `n`th picture, fetched by ID: nil when there is none, or the record there is not
    /// an `Attachment` named for the call and `n`, saved by `phone`, holding one file within
    /// `limit`. Throws as the store does when it cannot be asked.
    public static func fetch(call: String, n: Int, from phone: DeviceID, in database: any RecordDatabase) async throws -> Data? {
        guard (1...most).contains(n), let record = try await database.fetch(recordID(call: call, n: n)),
              record.type == TurnAttachment.recordType, record.string("name") == name(call: call, n: n),
              record.string("device") == phone.rawValue,
              let files = record.assets("file"), files.count == 1, files[0].count <= limit else { return nil }
        return files[0]
    }
}
