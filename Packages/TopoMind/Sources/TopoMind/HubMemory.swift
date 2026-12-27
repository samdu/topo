import Darwin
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
        /// The phone keeps the vault in its own storage.
        case onThePhone
        /// No phone has said where the vault is, in words this build reads.
        case unsaid
        /// The folder is there and this Mac may not read it, or it is no plain folder.
        case unreadable(String, why: String)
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
            case .unsaid:
                "the person's phone has not said where their memory is. Ask them to open Topo on it, up to date, and leave it open a moment; it may be in iCloud Drive already"
            case .unreadable(let path, let why):
                "the person's memory is at \(path) and this Mac could not read it: \(why). Do not take it for empty. If macOS refused, they can allow Topo Hub on this Mac, in System Settings under Privacy & Security, Files & Folders"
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

    /// Asks begun, and the newest whose answer was acted on: an answer a newer one overtook is
    /// asked for again, or it would lead the link back to a folder the phone has left.
    private var asked = 0, settled = 0
    /// When the phone was last known to keep the vault where the link leads.
    private var confirmed: Date?
    /// The folder the link last left, and the files in it written since it was last confirmed.
    private var left: (folder: String, names: [String])?

    /// The vault's folder, with the link to it made, or moved to where the phone says the vault is
    /// now (`VaultPlace`). A link leading outside iCloud Drive is the person's own and stands. Where
    /// the phone cannot be asked, or says nothing this build reads, the link from before does.
    @discardableResult
    public func vault() async throws -> URL {
        while true {
            asked += 1
            let mine = asked, began = Date()
            let answer: Result<VaultPlace?, any Error>
            do { answer = .success(try await store.place()) } catch { answer = .failure(error) }
            guard mine > settled else { continue }
            settled = mine
            return try follow(answer, asked: began)
        }
    }

    /// Nothing here waits, so no two callers have the link half made between them.
    private func follow(_ answer: Result<VaultPlace?, any Error>, asked began: Date) throws -> URL {
        let files = FileManager.default
        let leads = try? files.destinationOfSymbolicLink(atPath: link)
        let ours = leads?.hasPrefix(Self.plain(drive) + "/") ?? false
        if let leads, !ours {
            let theirs = URL(filePath: leads, relativeTo: URL(filePath: link).deletingLastPathComponent()).standardizedFileURL
            try Self.readable(Self.plain(theirs))
            return URL(filePath: Self.plain(theirs), directoryHint: .isDirectory)
        }
        if leads == nil, files.fileExists(atPath: link) { throw Missing.inTheWay(link) }
        func standing(or missing: Missing) throws -> URL {
            guard let leads else { throw missing }
            try Self.readable(leads)
            return URL(filePath: leads, directoryHint: .isDirectory)
        }
        switch answer {
        case .failure(let error): return try standing(or: .unasked("\(error)"))
        case .success(nil): return try standing(or: .unsaid)
        case .success(.phone?):
            if let leads { leave(leads) }
            throw Missing.onThePhone
        case .success(.iCloudDrive(let path)?):
            let vault = path.reduce(drive) { $0.appending(path: $1, directoryHint: .isDirectory) }
            let place = Self.plain(vault)
            do { try Self.readable(place, plainUnder: Self.plain(vault.deletingLastPathComponent())) } catch {
                // A link left leading to where the vault was would have the mind write there.
                if let leads, leads != place { leave(leads) }
                throw error
            }
            if leads != place {
                if let leads { leave(leads, unlinking: false) }
                try point(at: place)
            }
            confirmed = began
            return vault
        }
    }

    /// Puts the link in place in one step, so the name is never empty for the mind to make a folder at.
    private func point(at place: String) throws {
        try FileManager.default.createDirectory(atPath: (link as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let fresh = link + ".new-\(UUID().uuidString)"
        try FileManager.default.createSymbolicLink(atPath: fresh, withDestinationPath: place)
        // A rename takes the place of a link and never of a folder that is really there.
        guard rename(fresh, link) == 0 else {
            unlink(fresh)
            throw Missing.inTheWay(link)
        }
    }

    /// Lets go of the folder the link leads to, noting what was written there since the phone was
    /// last known to keep the vault in it: the mind may have been writing as the vault moved.
    private func leave(_ old: String, unlinking: Bool = true) {
        let made = (try? FileManager.default.attributesOfItem(atPath: link))?[.modificationDate] as? Date
        let since = confirmed ?? made ?? .distantPast
        var names: [String] = []
        let root = URL(filePath: old, directoryHint: .isDirectory)
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey]
        let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles, .producesRelativePathURLs])
        while names.count < 50, let file = walk?.nextObject() as? URL {
            guard let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true,
                  let changed = values.contentModificationDate, changed >= since else { continue }
            names.append(file.relativePath)
        }
        left = names.isEmpty ? nil : (old, names)
        // `unlink` takes a link away and never a folder.
        if unlinking { unlink(link) }
        confirmed = nil
    }

    /// What was written into the folder the vault has moved out of and is still there, said to the
    /// mind to put right: which text is the newer is not for a program to guess.
    public func leftBehind() -> String? {
        guard let left else { return nil }
        let still = left.names.filter { FileManager.default.fileExists(atPath: left.folder + "/" + $0) }
        guard !still.isEmpty else { self.left = nil; return nil }
        return "The person's memory has moved out of \(left.folder), and these were written there as it did: \(still.joined(separator: ", ")). If one is yours, move it to the same name under \(link), adding to a file that is already there and never replacing it. Leave any other alone."
    }

    /// Throws unless the folder can be listed: one that macOS or its permissions keep from this Mac
    /// would otherwise read as holding nothing.
    private static func readable(_ path: String, plainUnder parent: String? = nil) throws {
        for name in parent.map({ [$0, path] }) ?? [] {
            var info = stat()
            if lstat(name, &info) != 0 {
                if errno == ENOENT || errno == ENOTDIR { throw Missing.notArrived(path) }
                throw Missing.unreadable(path, why: String(cString: strerror(errno)))
            }
            // A link here would lead the mind out of the vaults' own folders.
            guard info.st_mode & S_IFMT == S_IFDIR else { throw Missing.unreadable(path, why: "\(name) is not a folder itself") }
        }
        guard let open = opendir(path) else {
            if errno == ENOENT || errno == ENOTDIR { throw Missing.notArrived(path) }
            throw Missing.unreadable(path, why: String(cString: strerror(errno)))
        }
        closedir(open)
    }

    /// The Things the memory holds, read as they are on this Mac now.
    public func things() async throws -> [Thing] {
        let vault = try await vault()
        guard let things = VaultPath(Thing.folder) else { return [] }
        do { try Self.readable(Self.plain(vault) + "/" + Thing.folder) } catch Missing.notArrived { return [] }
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
