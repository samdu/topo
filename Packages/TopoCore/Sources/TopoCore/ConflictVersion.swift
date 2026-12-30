import Foundation

/// What another device wrote of a file while this one's, or a third's, was on its way: iCloud Drive
/// chose one to show and keeps this one as a version of the file (`NSFileVersion`).
public struct ConflictVersion: Sendable {
    /// Where its contents are. A read of them is coordinated on this, which brings them here.
    public var url: URL
    public var date: Date
    /// The device it was saved on, as a file's name can hold it.
    public var device: String
    var read: @Sendable (URL) throws -> Data
    /// Says it is settled and takes it from the versions: one left there goes on to every device.
    /// This one alone, since another can have come since.
    var settle: @Sendable () throws -> Void

    public init(url: URL, date: Date, device: String?, read: @escaping @Sendable (URL) throws -> Data = { try Data(contentsOf: $0) },
                settle: @escaping @Sendable () throws -> Void) {
        let name = (device ?? "").map { "/:\\".contains($0) || $0.isNewline ? "-" : $0 }
        (self.url, self.date, self.read, self.settle) = (url, date, read, settle)
        self.device = name.isEmpty ? "another device" : String(name)
    }

    /// Those of the file at `url`; none for a file iCloud Drive does not carry.
    public static let unresolved: @Sendable (URL) -> [ConflictVersion] = { url in
        guard (try? url.resourceValues(forKeys: [.ubiquitousItemHasUnresolvedConflictsKey]))?.ubiquitousItemHasUnresolvedConflicts == true else { return [] }
        return (NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? []).map { version in
            nonisolated(unsafe) let version = version
            return ConflictVersion(url: version.url, date: version.modificationDate ?? .distantPast, device: version.localizedNameOfSavingComputer) {
                version.isResolved = true
                try version.remove()
            }
        }
    }
}
