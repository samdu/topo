import Darwin
import Foundation
import TopoCore

/// The person's memory on the hub: a link in the mind's working directory to the vault's one folder,
/// in iCloud Drive, where every device keeps it. The hub keeps no copy and syncs nothing: the mind
/// reads and writes the files where they are, and iCloud Drive carries them.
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
        case noThing(String)
        case unwritten(String, why: String)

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
                "there is something at \(path), where the link to the person's memory goes. Nothing in it reaches their phone. Tell them, and with their word move it to another name; do not delete it"
            case .unasked(let why):
                "where the person's memory is could not be read from iCloud: \(why)"
            case .noThing(let slug):
                "there is no Thing named \(slug); topo thing list has them all"
            case .unwritten(let slug, let why):
                "it was not done to \(slug): \(why)"
            }
        }
    }

    private let link: String
    /// The mind's Claude Code config directory, whose settings let it into the vault.
    private let config: URL
    private let store: MemoryStore
    private let device: DeviceID
    /// This Mac's iCloud Drive and the other apps' folders in it, `~/Library/Mobile Documents`.
    private let drive: URL
    /// Has iCloud Drive bring the files under a folder that it has taken off this Mac.
    private let warm: @Sendable (URL) async -> VaultDownloads.Report

    /// Has every file this process and the ones it starts open be brought by iCloud Drive where it
    /// has been taken off this Mac: a process nobody opened from a login shell is otherwise refused it
    /// (`EDEADLK`), and so would the mind be, in its own reads of the vault. Before the mind starts.
    public static func bringsWhatIsOpened() {
        setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS, IOPOL_MATERIALIZE_DATALESS_FILES_ON)
    }

    public init(folder: URL, config: URL, store: MemoryStore, device: DeviceID,
                drive: URL = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Mobile Documents", directoryHint: .isDirectory),
                warm: @escaping @Sendable (URL) async -> VaultDownloads.Report = { await VaultDownloads.warm($0) }) {
        (link, self.config, self.store, self.device, self.drive, self.warm) = (Self.plain(folder), config, store, device, drive, warm)
    }

    /// The ask that ends last of those begun: the next waits for it, so what the phone said is
    /// followed in the order it was read, and an older word never leads the link back.
    private var last: Task<URL, any Error>?

    /// The vault's folder, with the link to it made, or moved to where the phone says the vault is
    /// now (`VaultPlace`). A link leading outside iCloud Drive is the person's own and stands. Where
    /// the phone cannot be asked, or says nothing this build reads, the link from before does.
    @discardableResult
    public func vault() async throws -> URL {
        let before = last
        let ask = Task {
            _ = await before?.result
            let answer: Result<VaultPlace?, any Error>
            do { answer = .success(try await store.place()) } catch { answer = .failure(error) }
            do { return try follow(answer) } catch {
                if (try? FileManager.default.destinationOfSymbolicLink(atPath: link)) == nil {
                    try? allow(nil)
                    hold("\(error)")
                }
                throw error
            }
        }
        last = ask
        let vault = try await ask.value
        // Nothing waits for it: a version still on its way would hold up every look at the memory.
        Task { await settle(vault) }
        return vault
    }

    private var settled = ContinuousClock.now - .seconds(60)

    /// Keeps what another device wrote of a file while this Mac did (`settleConflicts`), at most once
    /// a minute. What is not kept now stays iCloud's to hold, for the next look here or on a phone.
    private func settle(_ vault: URL) async {
        guard settled.duration(to: .now) >= .seconds(60) else { return }
        settled = .now
        do {
            if let left = try await mirror(vault).settleConflicts().complaint { TopoLog(.cloud).notice("memory: \(left)") }
        } catch { TopoLog(.cloud).notice("memory: what two devices wrote at once was not looked at (\(error))") }
    }

    /// Nothing here waits, so no two callers have the link half made between them.
    private func follow(_ answer: Result<VaultPlace?, any Error>) throws -> URL {
        let files = FileManager.default
        let leads = try? files.destinationOfSymbolicLink(atPath: link)
        if let leads, !leads.hasPrefix(Self.plain(drive) + "/") {
            try allow(nil)
            let theirs = URL(filePath: leads, relativeTo: URL(filePath: link).deletingLastPathComponent()).standardizedFileURL
            do { try Self.readable(Self.plain(theirs)) } catch Missing.notArrived(let path) {
                throw Missing.unreadable(path, why: "the link at \(link) leads there, and nothing is there now")
            }
            return URL(filePath: Self.plain(theirs), directoryHint: .isDirectory)
        }
        if leads == nil, !holds, files.fileExists(atPath: link) { throw Missing.inTheWay(link) }
        let place: String
        switch answer {
        case .success(.iCloudDrive(let path)?): place = ([Self.plain(drive)] + path).joined(separator: "/")
        case .success(.phone?):
            // `unlink` takes a link away and never a folder.
            if leads != nil { unlink(link) }
            throw Missing.onThePhone
        case .success(nil):
            place = try standing(leads, or: .unsaid)
        case .failure(let error):
            place = try standing(leads, or: .unasked("\(error)"))
        }
        do {
            try plainFolder(place)
            try Self.readable(place)
        } catch {
            // A link left leading to where the vault was, or through a link into somewhere else, would
            // have the mind write there. A folder this Mac may not read just now is waited for.
            if case Missing.unreadable = error, leads == place, (try? plainFolder(place)) != nil { throw error }
            if leads != nil { unlink(link) }
            throw error
        }
        try allow(place)
        if leads != place { try point(at: place) }
        return URL(filePath: place, directoryHint: .isDirectory)
    }

    /// Where the link from before leads, when that is a folder a phone could have named: any other in
    /// iCloud Drive would let the mind into more than a vault, and its link goes.
    private func standing(_ leads: String?, or missing: Missing) throws -> String {
        guard let leads else { throw missing }
        let path = leads.dropFirst(Self.plain(drive).count + 1).split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard VaultPlace.iCloudDrive(at: path) != nil else {
            unlink(link)
            throw missing
        }
        return leads
    }

    private func allow(_ folder: String?) throws {
        try MindHome.allow(folder, under: Self.plain(drive), config: config)
    }

    /// Throws where the folder, or one above it up to and with iCloud Drive's own, is gone or is a
    /// link, which would lead the mind out of the vaults' folders. One that cannot be looked at is neither.
    private func plainFolder(_ place: String) throws {
        let root = Self.plain(drive)
        let names = place.dropFirst(root.count + 1).split(separator: "/")
        guard !names.contains("..") else { throw Missing.unreadable(place, why: "it is no plain path") }
        for depth in 0...names.count {
            let path = ([root] + names.prefix(depth).map(String.init)).joined(separator: "/")
            var info = stat()
            if lstat(path, &info) != 0 {
                if errno == ENOENT || errno == ENOTDIR { throw Missing.notArrived(place) }
                return
            }
            guard info.st_mode & S_IFMT == S_IFDIR else { throw Missing.unreadable(place, why: "\(path) is not a folder itself") }
        }
    }

    private static let held = "Topo Hub: there is no memory here. "

    /// Whether the name is held by this hub's own file.
    private var holds: Bool {
        // One line and no more: words added to it are somebody's.
        guard let text = try? String(contentsOfFile: link, encoding: .utf8) else { return false }
        return text.hasPrefix(Self.held) && text.hasSuffix("\n") && !text.dropLast().contains("\n")
    }

    /// A file at the link's name while there is no folder to link to, saying why: with nothing there
    /// the mind makes a folder of its own, which reaches no phone and stands in the link's way.
    private func hold(_ why: String) {
        let files = FileManager.default
        let ours = holds, taken = files.fileExists(atPath: link)
        guard (try? files.destinationOfSymbolicLink(atPath: link)) == nil, ours || !taken else { return }
        try? files.createDirectory(atPath: (link as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let line = why.split(whereSeparator: \.isNewline).joined(separator: " ")
        try? Data("\(Self.held)\(line)\n".utf8).write(to: URL(filePath: link), options: .atomic)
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

    /// Throws unless the folder can be listed: one that macOS or its permissions keep from this Mac
    /// would otherwise read as holding nothing.
    private static func readable(_ path: String) throws {
        guard let open = opendir(path) else {
            if errno == ENOENT || errno == ENOTDIR { throw Missing.notArrived(path) }
            throw Missing.unreadable(path, why: String(cString: strerror(errno)))
        }
        closedir(open)
    }

    /// Pins a Thing or puts it away, or takes either back. Throws why it could not be.
    public func place(_ slug: String, pinned: Bool? = nil, archived: Bool? = nil) async throws {
        let vault = try await vault()
        guard let path = VaultPath("\(Thing.folder)/\(slug)/\(Thing.shelf)") else { throw Missing.noThing(slug) }
        // Another device's, come in meanwhile, is read again and written over once.
        for _ in 0..<2 {
            guard let thing = try await things(in: vault).first(where: { $0.slug == slug }) else { throw Missing.noThing(slug) }
            guard thing.files[Thing.shelf] == nil || Thing.place(from: thing.files[Thing.shelf]) != nil else {
                throw Missing.unwritten(slug, why: "its page has a \(Thing.shelf) of its own")
            }
            let text = Thing.placed(pinned: pinned ?? thing.pinned, archived: archived ?? thing.archived)
            switch try await mirror(vault).replace(path, expecting: thing.files[Thing.shelf], with: text) {
            case .written: return
            case .changed: continue
            case .blocked(let why): throw Missing.unwritten(slug, why: why)
            }
        }
        throw Missing.unwritten(slug, why: "it is being changed elsewhere; try again")
    }

    /// Deletes a Thing for good: says so beside its folder and takes the folder away, which iCloud Drive
    /// takes from the other devices. Each of those takes its keys. One
    /// deleted already is deleted again, with what has come back under its name.
    public func delete(_ slug: String) async throws {
        let vault = try await vault()
        if try await !things(in: vault).contains(where: { $0.slug == slug }) {
            guard let path = ThingDeletion.path(of: slug), case .text(let said) = try await mirror(vault).contents(at: path),
                  ThingDeletion.read([path: said]).contains(slug) else { throw Missing.noThing(slug) }
        }
        guard try await mirror(vault).deleteThing(slug) else { throw Missing.unwritten(slug, why: "its folder's name is no Thing's, or the memory cannot be written to now") }
    }

    /// The Things the memory holds, read as they are on this Mac now.
    public func things() async throws -> [Thing] { try await things(in: vault()) }

    /// It is never synced: a folder in iCloud Drive is nobody's to mirror.
    private func mirror(_ vault: URL) -> VaultMirror { VaultMirror(directory: vault, store: store, device: device) }

    private func things(in vault: URL) async throws -> [Thing] {
        guard let things = VaultPath(Thing.folder) else { return [] }
        do { try Self.readable(Self.plain(vault) + "/" + Thing.folder) } catch Missing.notArrived { return [] }
        // All at once, and for so long: a Thing whose files are still away then says so.
        _ = await warm(vault.appending(path: Thing.folder, directoryHint: .isDirectory))
        let read = try await mirror(vault).texts(under: things)
        return Thing.read(read.files, unreadable: read.unreadable, others: read.others, changed: read.changed)
    }

    /// A path ending in a slash names what a link points at, not the link.
    private static func plain(_ url: URL) -> String {
        let path = url.path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }
}
