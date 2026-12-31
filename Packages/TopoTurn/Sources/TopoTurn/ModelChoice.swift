import Foundation
import TopoCore

/// The person's choice of model, where every device can read it: one record in the zone
/// (`ModelChoice`, `choice/model`), which the device a choice is made on writes at once, every
/// device follows (`SharedModel`), and whichever runs the mind reads when it has a turn to answer.
///
/// A record of its own rather than a field of the turn, because a save the schema refuses
/// (a build that writes it against an environment it was never deployed to) loses only the
/// choice, never the person's turn, which a field in the turn's atomic batch would take with it.
/// It holds the family's alias (`ClaudeModel.rawValue`), never the model a debug build is pinned
/// to: the pin is each build's own (`ClaudeModel.effective`).
public enum ModelChoice {
    public static let recordType = "ModelChoice"
    public static let recordID = RecordID("choice/model")

    /// The choice the record holds, or nil when there is none or it names no choice (`ClaudeModel(setting:)`).
    public static func read(from database: any RecordDatabase) async throws -> ClaudeModel? {
        said(by: try await database.fetch(recordID))
    }

    /// The choice `record` holds, the record as fetched by `recordID` (nil when there is none).
    public static func said(by record: Record?) -> ClaudeModel? {
        record.flatMap { $0.string("model") }.flatMap(ClaudeModel.init(setting:))
    }

    /// When the choice `record` holds was made; one that does not say is older than any.
    public static func made(_ record: Record) -> Date { record.date("at") ?? .distantPast }

    /// Makes the record say `model`, chosen on `device` at `at`: nothing when it already does,
    /// chosen then, and nothing when it holds a later choice, which is returned. Otherwise a compare-and-set
    /// over the version read, tried again when another device wrote between, and thrown when it
    /// keeps losing.
    @discardableResult
    public static func say(_ model: ClaudeModel, at: Date = Date(), by device: DeviceID, to database: any RecordDatabase) async throws -> Record? {
        var current = try await database.fetch(recordID), tries = 0
        while true {
            if let current, made(current) > at { return current }
            if let current, current.string("model") == model.rawValue, made(current) >= at { return nil }
            let record = Record(type: recordType, id: recordID, fields: [
                "model": .string(model.rawValue),
                "device": .string(device.rawValue),
                "at": .date(at),
            ], changeTag: current?.changeTag)
            do {
                _ = try await database.save([record])
                return nil
            } catch RecordDatabaseError.serverRecordChanged(let id, let server) {
                tries += 1
                guard tries < 3 else { throw RecordDatabaseError.serverRecordChanged(id, server: server) }
                current = server
            }
        }
    }
}
