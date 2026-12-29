import Foundation

/// The line a person's turn carries for an image or a file shared with Topo or attached in it
/// (the phone's `ShareInbox.text`), read back out of the turn's words:
/// `[<how>: an image|a file, kept at /home/topo/shared/<nonce>/<name> (<n> bytes)]`, on a line of
/// its own. Only that line, under the guest's `shared` folder, with a nonce and a name that are each
/// one plain path component, is taken: a turn's words come from the log, which any of the person's
/// devices writes, so nothing else in them is ever read as a path.
public struct AttachmentLine: Equatable, Sendable {
    public enum Kind: String, Sendable { case image, file }

    /// What the line says of where the file came from.
    public let how: String
    public let kind: Kind
    /// The file's path in the phone's guest.
    public let path: String
    /// The folder under `shared/` (the share's nonce, lowercased) and the file's name, each one component.
    public let nonce: String
    public let name: String
    /// The line's own range in the text it was read from.
    public let range: Range<String.Index>

    /// The guest's folder shared images and files are kept under.
    public static let sharedFolder = "/home/topo/shared/"
    /// What the phone says of where a file came from, and nothing else: a line that says anything
    /// else there is the person's words.
    public static let hows: Set<String> = ["Shared with Topo from another app", "Attached in Topo from this phone"]

    /// The first such line in `text` (of `kind`, when one is named), nil when there is none.
    public static func find(in text: String, kind: Kind? = nil) -> AttachmentLine? {
        var offset = text.startIndex
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let start = offset
            offset = line.endIndex < text.endIndex ? text.index(after: line.endIndex) : line.endIndex
            if let found = read(line, range: start..<line.endIndex), kind == nil || found.kind == kind { return found }
        }
        return nil
    }

    private static let kinds: [(marker: String, kind: Kind)] = [(": an image, kept at ", .image), (": a file, kept at ", .file)]

    private static func read(_ line: Substring, range: Range<String.Index>) -> AttachmentLine? {
        guard line.hasPrefix("["), line.hasSuffix(" bytes)]") else { return nil }
        // The first marker in the line: the how stands before it, and a name may hold the words of
        // either marker after it.
        guard let (marker, kind) = kinds.compactMap({ k in line.range(of: k.marker).map { ($0, k.kind) } })
            .min(by: { $0.0.lowerBound < $1.0.lowerBound }) else { return nil }
        let how = String(line[line.index(after: line.startIndex)..<marker.lowerBound])
        guard hows.contains(how) else { return nil }
        // The marker's last space can be the suffix's first, so the two are judged to stand apart
        // before the words between them are taken.
        let suffix = line.index(line.endIndex, offsetBy: -" bytes)]".count)
        guard marker.upperBound <= suffix else { return nil }
        let rest = line[marker.upperBound..<suffix]
        // The size is the last " (<digits>" of the line; the path is everything before it, so a
        // name with brackets or spaces in it is read whole.
        guard let open = rest.range(of: " (", options: .backwards) else { return nil }
        let digits = rest[open.upperBound...]
        guard !digits.isEmpty, digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isNumber) else { return nil }
        let path = String(rest[..<open.lowerBound])
        guard path.hasPrefix(sharedFolder) else { return nil }
        let parts = path.dropFirst(sharedFolder.count).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, isNonce(parts[0]), isPlain(parts[1]) else { return nil }
        return AttachmentLine(how: how, kind: kind, path: path, nonce: String(parts[0]), name: String(parts[1]), range: range)
    }

    /// The folder the phone names for a share: its nonce, lowercased, which is letters, digits and
    /// dashes.
    public static func isNonce(_ part: Substring) -> Bool {
        (1...64).contains(part.count) && part.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
    }

    /// One path component that names something in its folder: not empty, not hidden, no
    /// separator and no control or line-breaking character, judged scalar by scalar.
    public static func isPlain(_ part: Substring) -> Bool {
        !part.isEmpty && !part.hasPrefix(".")
            && !part.unicodeScalars.contains { $0 == "/" || $0.value < 0x20 || (0x7f...0x9f).contains($0.value)
                || $0 == "\u{2028}" || $0 == "\u{2029}" }
    }
}

/// The bytes of a file a person's turn names (`AttachmentLine`), carried for a device other than
/// the phone that kept it: one record per turn, `attachment/<nonce>`, under the turn's nonce,
/// holding the file as a `CKAsset`. The phone writes it before it saves a turn for another
/// device to answer, create-only, and the hub fetches it by ID when it answers that turn.
///
/// A record of its own rather than a field of the turn: the turn's record is read by every device
/// with every read of the log and rides in the lease's batch, which a file of up to 20 MB has no
/// place in; and a save the schema refuses loses only the file, never the person's turn. The hub
/// deletes it once its reply is in the log, since the zone's feed carries every field to every
/// device while it stands; a turn answered again finds the file in the mind's home.
public enum TurnAttachment {
    public static let recordType = "Attachment"
    /// The most a file may be, as the phone's share store keeps it (`Share.fileLimit`).
    public static let limit = 20 * 1024 * 1024

    public static func recordID(nonce: String) -> RecordID { RecordID("attachment/" + nonce.lowercased()) }

    /// `record` as a listing of the zone holds it (`records(ofType:)`, every store alike): an
    /// `Attachment`'s fields without its file, whose bytes a fetch by ID alone brings. A listing is
    /// kept, in memory and on disk, by every device that reads the zone, and a file kept there
    /// would stand on every one of them and be written again with every change to the zone.
    public static func listed(_ record: Record) -> Record {
        guard record.type == recordType, record.fields["file"] != nil else { return record }
        var listed = record
        listed.fields["file"] = nil
        return listed
    }

    /// The record for `line`'s file.
    public static func record(_ line: AttachmentLine, data: Data, by device: DeviceID, at: Date = Date()) -> Record {
        Record(type: recordType, id: recordID(nonce: line.nonce), fields: [
            "name": .string(line.name),
            "file": .assets([data]),
            "device": .string(device.rawValue),
            "at": .date(at),
        ])
    }

    public enum SaveError: Error, Equatable {
        /// The file is over `limit`: refused, never cut.
        case tooLarge
    }

    /// Saves `line`'s file, create-only. A record already there under the nonce is an earlier save
    /// of the same file (a turn sent again), and is taken as done.
    public static func save(_ line: AttachmentLine, data: Data, by device: DeviceID, to database: any RecordDatabase) async throws {
        guard data.count <= limit else { throw SaveError.tooLarge }
        do {
            _ = try await database.save([record(line, data: data, by: device)])
        } catch RecordDatabaseError.serverRecordChanged {
            return
        }
    }

    public enum Fetched: Equatable, Sendable {
        case file(Data)
        /// No record under the nonce, or one that does not hold this line's file.
        case none
    }

    /// The file `line` names, fetched by ID. A record whose name is not the line's, that holds
    /// other than one file or one over `limit`, is no file. Throws as the store does when it cannot
    /// be asked.
    public static func fetch(_ line: AttachmentLine, from database: any RecordDatabase) async throws -> Fetched {
        guard let record = try await database.fetch(recordID(nonce: line.nonce)),
              record.type == recordType, record.string("name") == line.name,
              let files = record.assets("file"), files.count == 1, files[0].count <= limit else { return .none }
        return .file(files[0])
    }
}
