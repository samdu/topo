import Foundation
import TopoCore

/// The person's memory on the hub: a link in the mind's working directory to the vault's one folder,
/// in iCloud Drive, where the phone keeps it. The hub keeps no copy and syncs nothing: the mind reads
/// and writes the files where they are, and iCloud Drive carries them.
public actor HubMemory {
    /// The link's name in the mind's working directory. A released hub and a development-signed one
    /// share that directory and not their records, so each follows its own phone's folder.
    public static func folder(production: Bool) -> String { production ? "memory" : "memory-development" }

    /// Why there is no memory to work in, said to the mind for it to tell the person.
    public enum Missing: Error, Equatable, CustomStringConvertible {
        /// The phone keeps the vault in its own storage, or has not said where it is.
        case onThePhone
        /// The phone's folder is in iCloud Drive and has not reached this Mac.
        case notArrived(String)
        /// Something that is not the hub's link is at the link's name.
        case inTheWay(String)
        /// Where the vault is could not be asked, and no link stands from before.
        case unasked(String)

        public var description: String {
            switch self {
            case .onThePhone:
                "the person's memory is not in iCloud Drive yet, so this Mac cannot reach it. Tell them to move it there on their phone, in Topo's settings under Memory; until then you have no notes or Things of theirs here"
            case .notArrived(let path):
                "the person's memory is in iCloud Drive and its folder is not on this Mac yet (\(path)). It may still be on its way; if it stays away, ask them whether this Mac is signed in to the same Apple Account with iCloud Drive on"
            case .inTheWay(let path):
                "there is a folder at \(path), where the link to the person's memory goes. Nothing in it reaches their phone. Tell them, and with their word move it to another name; do not delete it"
            case .unasked(let why):
                "where the person's memory is could not be read from iCloud: \(why)"
            }
        }
    }

    private let link: String
    private let store: MemoryStore
    private let device: DeviceID
    /// This Mac's iCloud Drive and the other apps' folders in it, `~/Library/Mobile Documents`.
    private let drive: URL

    public init(folder: URL, store: MemoryStore, device: DeviceID,
                drive: URL = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Mobile Documents", directoryHint: .isDirectory)) {
        (link, self.store, self.device, self.drive) = (Self.plain(folder), store, device, drive)
    }

    /// The vault's folder, with the link to it made, or moved to where the phone says the vault is
    /// now (`VaultPlace`). A link leading outside iCloud Drive is the person's own and stands. Where
    /// the phone cannot be asked, the link from before does.
    @discardableResult
    public func vault() async throws -> URL {
        let asked: Result<VaultPlace?, any Error>
        do { asked = .success(try await store.place()) } catch { asked = .failure(error) }
        // Nothing below waits, so two callers never have the link half made between them.
        let files = FileManager.default
        let leads = try? files.destinationOfSymbolicLink(atPath: link)
        let ours = leads?.hasPrefix(Self.plain(drive) + "/") ?? false
        if let leads, !ours { return URL(filePath: leads, directoryHint: .isDirectory) }
        if leads == nil, files.fileExists(atPath: link) { throw Missing.inTheWay(link) }
        switch asked {
        case .failure(let error):
            guard let leads else { throw Missing.unasked("\(error)") }
            return URL(filePath: leads, directoryHint: .isDirectory)
        case .success(.iCloudDrive(let path)?):
            let vault = path.reduce(drive) { $0.appending(path: $1, directoryHint: .isDirectory) }
            var isFolder: ObjCBool = false
            guard files.fileExists(atPath: Self.plain(vault), isDirectory: &isFolder), isFolder.boolValue else {
                // A link left leading to where the vault was would have the mind write there.
                if leads != nil { try files.removeItem(atPath: link) }
                throw Missing.notArrived(Self.plain(vault))
            }
            if leads != Self.plain(vault) {
                if leads != nil { try files.removeItem(atPath: link) }
                try files.createDirectory(atPath: (link as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                try files.createSymbolicLink(atPath: link, withDestinationPath: Self.plain(vault))
            }
            return vault
        case .success(.phone?), .success(nil):
            if leads != nil { try files.removeItem(atPath: link) }
            throw Missing.onThePhone
        }
    }

    /// The Things the memory holds, read as they are on this Mac now.
    public func things() async throws -> [Thing] {
        let vault = try await vault()
        guard let things = VaultPath(Thing.folder) else { return [] }
        // The mirror's coordinated read, which has iCloud Drive bring a file it has taken off this
        // Mac. It is never synced: the vault is the phone's to mirror.
        let read = try await VaultMirror(directory: vault, store: store, device: device).texts(under: things)
        return Thing.read(read.files, unreadable: read.unreadable)
    }

    /// A path ending in a slash names what a link points at, not the link.
    private static func plain(_ url: URL) -> String {
        let path = url.path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }
}
