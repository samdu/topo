import CryptoKit
import Foundation

/// What a conflict copy is called. One rule, in one place, because two things derive the name:
/// the vault, reading a fork in the store, and a transfer, finding a file already standing where
/// one it is carrying goes.
///
/// `Meeting notes (Conflicted copy hub 202609051930).md`, beside the file it is a copy of: what
/// Obsidian Sync names one, so a vault full of them reads the way its own do. The stamp is UTC,
/// since every device derives this name and they agree on no other clock.
///
/// A name already in use is somebody's file, and a copy never takes a name off a file that is
/// really there, so it keeps looking: `discriminator` first when the caller has one that is
/// stable — a revision's sequence number — and then a count.
public enum ConflictCopy {
    public static func path(of origin: VaultPath, device: DeviceID, at date: Date,
                            discriminator: String = "",
                            avoiding taken: some Collection<VaultPath>) -> VaultPath {
        // A name differing only in case is the same name on the ordinary Mac disk, so it counts
        // as taken.
        let held = Set(taken.map { $0.string.lowercased() })
        func free(_ path: VaultPath) -> Bool { !held.contains(path.string.lowercased()) }
        let (stem, ext) = origin.stemAndExtension
        let name = "\(stem) (Conflicted copy \(device.rawValue) \(stamp(date))"
        var candidate = origin.sibling(named: name + ")" + ext)
        if free(candidate) { return candidate }
        let tail = discriminator.isEmpty ? "" : " " + discriminator
        candidate = origin.sibling(named: "\(name)\(tail))\(ext)")
        var count = 2
        while !free(candidate) {
            candidate = origin.sibling(named: "\(name)\(tail) \(count))\(ext)")
            count += 1
        }
        return candidate
    }

    /// Whether `candidate` is a conflict copy of `origin` — a name this made, in the same folder,
    /// for the same file. Read by a transfer running again after one that stopped partway, to
    /// tell the copy it wrote itself from one of the person's own files.
    public static func isCopy(_ candidate: VaultPath, of origin: VaultPath) -> Bool {
        guard candidate.components.dropLast() == origin.components.dropLast() else { return false }
        let (stem, ext) = origin.stemAndExtension
        return candidate.name.hasPrefix("\(stem) (Conflicted copy ") && candidate.name.hasSuffix(")\(ext)")
    }

    /// Whether a file's name is one this made, of whatever file.
    public static func isCopy(_ name: String) -> Bool { name.contains(" (Conflicted copy ") }

    static func stamp(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return String(format: "%04d%02d%02d%02d%02d", parts.year ?? 0, parts.month ?? 0,
                      parts.day ?? 0, parts.hour ?? 0, parts.minute ?? 0)
    }
}

/// Carrying the vault's files from one folder to another, and saying whether every one of them
/// arrived.
///
/// This is the middle of the move and none of its edges: the coordination, the security scope and
/// the commit are the caller's, and this runs inside them, over the two folders it is handed. It
/// copies and verifies; it removes nothing. So a transfer that throws has changed the destination
/// and nothing else, which is what lets the caller leave the home where it was and try again.
///
/// The mirror's baseline travels with the files. `.topo/mirror.json` is what the folder has been
/// shown, so a move that left it behind would make every file in the new folder read as a local
/// edit and re-parent the lot; carried, an edit made on another device while the move ran is still
/// concurrent and a deletion the folder knew is still known.
///
/// A file already in the destination is the person's and is kept: an identical one is nothing to
/// do, and a different one keeps its name while the file being carried lands beside it under a
/// conflict copy's name.
///
/// A destination with a baseline of its own is a memory already, which another device works in, and
/// its baseline is the last this memory's store and that folder had in common. So a file carried
/// that is as that baseline has it is one the folder had and has since changed or deleted, and it
/// is left behind (`known`). Where the source is `level` with the store, a file the folder still
/// has as its baseline does is one only the source has changed, and the source's replaces it, and
/// so does the baseline; otherwise the folder's own baseline stands. A newer transcript of a Thing's
/// agent takes the place of an older one. Nothing else in the destination is overwritten, and a file that is there and has not arrived on this device stops the transfer.
///
/// Running again after one that stopped partway writes over what it wrote, file by file, and that
/// holds for a conflict copy too: a copy of this very file already standing there with these very
/// bytes is this transfer's own work from the attempt before, so it is left as it is rather than
/// written again under the next free name. Two copies of one file is what a retry would otherwise
/// leave, and the source is removed after the commit, so nobody would be able to tell them apart.
public enum VaultTransfer {
    /// What a transfer did, as paths relative to the destination.
    public struct Outcome: Sendable, Equatable {
        /// Files written at the path they had in the source.
        public var copied: [String] = []
        /// Files that landed under a conflict copy's name, because the destination already held
        /// a different file at theirs: the source's path and the name it took.
        public var conflicted: [String: String] = [:]
        /// Files left behind because the destination, a memory already, had them as they are and has
        /// something newer, or has deleted them.
        public var known: [String] = []
        /// Files the destination already held, byte for byte, or for an agent's transcript as new or
        /// newer. Nothing was written for these.
        public var identical: [String] = []
        /// Names in the source this did not carry: a link, a folder that is not on the way to a
        /// file, anything hidden that is not the baseline, a path a vault cannot hold.
        public var skipped: [String] = []
        /// Whether `.topo/mirror.json` was carried. False when the source had none.
        public var baseline = false
        /// Files the source has deleted since the two were level, taken out of the destination.
        public var removed: [String] = []
        /// What every file of the source said, by digest.
        public var digests: [String: String] = [:]
    }

    /// Why a transfer stopped. Each one leaves the destination holding whatever had already been
    /// written and the source untouched.
    public enum Failure: Error, Equatable {
        /// A file in the source could not be read.
        case unreadable(String)
        /// A file is in the destination and iCloud has not brought it to this device, so what it
        /// says cannot be weighed against the one being carried.
        case notArrived(String)
        /// A file could not be written into the destination.
        case unwritable(String)
        /// A file was written and read back as something else. The one failure that is not about
        /// permission or space: it says the bytes did not arrive, which is the whole reason the
        /// commit waits for this.
        case unverified(String)
        /// A name that is a file on one side and a folder on the other. The store keeps both —
        /// two devices can write `notes` and `notes/today.md` without either being wrong, and
        /// `MemoryVault` shows the one standing where the folder has to go beside it under a
        /// copy's name — but one disk holds only one of them at that name, so there is nothing
        /// the transfer could write that would leave the person both.
        case obstructed(String, Obstruction)
    }

    /// Which side of a name's collision is the folder.
    public enum Obstruction: String, Equatable, Sendable {
        /// The new home holds a folder at a name the memory has a file at.
        case folderInTheNewHome
        /// The new home holds a file at a name the memory keeps a folder under.
        case fileInTheNewHome
    }

    /// The baseline, which is carried and is not a vault path.
    public static let baselineName = ".topo/mirror.json"
    /// What was carried into a shared folder as it was made, and what one held as this device left it:
    /// the first in the folder, the second in the app's own. Neither is a sync's.
    public static let carriedName = ".topo/carried.json"
    public static let leftName = ".topo/left.json"

    private struct Kept: Codable {
        var place: String
        var files: [String: String]
        init(place: String, files: [String: String]) { (self.place, self.files) = (place, files) }
        init?(json: Data) {
            guard let kept = try? JSONDecoder().decode(Kept.self, from: json) else { return nil }
            self = kept
        }
    }

    /// Keeps what a copy carried in the folder it went into, once, and what was left in the app's own.
    public static func keep(_ outcome: Outcome, of place: VaultPlace, leaving: Bool, under root: URL) throws {
        let name = leaving ? leftName : carriedName
        if !leaving, try standing(name, under: root) != nil { return }
        try self.place(JSONEncoder().encode(Kept(place: place.url, files: outcome.digests)), at: name, under: root)
    }

    /// What `place` held as this device last left it, kept in the app's own folder; nil for another.
    public static func left(_ place: VaultPlace, keptIn root: URL) -> [String: String]? {
        FileManager.default.contents(atPath: url(of: leftName, under: root).path(percentEncoded: false))
            .flatMap(Kept.init(json:)).flatMap { $0.place == place.url ? $0.files : nil }
    }

    /// Copies every file of the vault from `source` into `destination` and reads each one back.
    /// Throws at the first file that cannot be read, written or verified.
    ///
    /// What each file is weighed by is what the two last had in common: `left`, what the destination
    /// held as this device last left it, or else the destination's own baseline. `level` is the source
    /// being the newer of the two wherever the destination still says that: just synced with the store
    /// in full, or the folder being left. The baseline is written last, so a copy cut short leaves no
    /// word that the files it had not come to were ever there.
    public static func copy(from source: URL, to destination: URL, device: DeviceID,
                            at now: Date, level: Bool = false, left: [String: String]? = nil) throws -> Outcome {
        var outcome = Outcome()
        let disk = FileManager.default
        try disk.createDirectory(at: destination, withIntermediateDirectories: true)

        // What the destination already holds, so a name in use is known before anything is
        // written and a second conflict copy does not take the first one's name.
        var taken = Set(vaultPaths(in: destination))

        // What the destination and the store last had in common, by path, where it is a memory already.
        let its = try standing(baselineName, under: destination).map(VaultMirror.digests(inBaseline:))
        let joined = left ?? its
        // What was carried in as the folder was made is known to it too, whatever it says now.
        let carried = try left == nil ? standing(carriedName, under: destination).flatMap(Kept.init(json:))?.files : nil
        var baseline: Data?

        let found = entries(in: source)
        outcome.skipped = found.skipped
        // After a first keep cut off, what is said of the agent is only where it waits.
        let waits = found.files.compactMap(ThingAgent.about(besideTranscript:)).filter { waiting(for: $0, under: source) != nil }
        for relative in Set(found.files + waits).sorted() {
            let from = waiting(for: relative, under: source) ?? url(of: relative, under: source)
            guard let data = disk.contents(atPath: from.path(percentEncoded: false)) else {
                // A transcript iCloud Drive has not brought here is not worth the move, and the
                // person cannot see the file it would be refused over.
                if ThingAgent.isKept(relative) {
                    outcome.skipped.append(relative)
                    continue
                }
                throw Failure.unreadable(relative)
            }
            if let collision = obstruction(to: relative, under: destination) { throw collision }
            if relative == baselineName, its != nil, !level {
                outcome.known.append(relative)
                continue
            }
            if relative == baselineName {
                baseline = data
                continue
            }
            if ThingAgent.isKept(relative) {
                // With its date, which is what says how new it is. The newer of two stands.
                let date = Self.date(of: from), there = Self.date(of: url(of: relative, under: destination))
                let stands: Bool
                if let transcript = ThingAgent.transcript(besideAbout: relative),
                   let theirDate = Self.second(of: url(of: transcript, under: destination)) {
                    // What is said of an agent goes with its transcript, whatever its own date. The transcript
                    // has gone ahead of it, so it goes where this one's is the version there now.
                    let ours = url(of: transcript, under: source), theirs = url(of: transcript, under: destination)
                    let isOurs = Self.second(of: ours) == theirDate
                        && disk.contentsEqual(atPath: plainPath(ours), andPath: plainPath(theirs))
                    stands = !isOurs || disk.contentsEqual(atPath: plainPath(from), andPath: plainPath(url(of: relative, under: destination)))
                } else {
                    stands = there.map { $0 >= date ?? .distantPast } ?? false
                }
                if stands {
                    outcome.identical.append(relative)
                } else {
                    try place(data, at: relative, under: destination, dated: date)
                    outcome.copied.append(relative)
                }
                continue
            }
            guard let path = VaultPath(relative) else {
                outcome.skipped.append(relative)
                continue
            }
            var landing = path
            let there = try standing(relative, under: destination)
            let own = digest(data)
            outcome.digests[relative] = own
            if there != data, joined?[relative] == own || carried?[relative] == own {
                outcome.known.append(relative)
                continue
            }
            if let there, there == data || !(level && joined?[relative] == digest(there)) {
                if there == data {
                    outcome.identical.append(relative)
                    continue
                }
                if let already = copyAlreadyThere(of: path, holding: data, among: taken,
                                                  under: destination) {
                    outcome.conflicted[relative] = already.string
                    outcome.identical.append(relative)
                    continue
                }
                landing = ConflictCopy.path(of: path, device: device, at: now, avoiding: taken)
                outcome.conflicted[relative] = landing.string
            }
            taken.insert(landing)
            try place(data, at: landing.string, under: destination)
            if landing == path { outcome.copied.append(relative) }
        }
        if level {
            let kept = Set(found.files + found.skipped)
            for (relative, shown) in (joined ?? [:]).sorted(by: { $0.key < $1.key }) where !kept.contains(relative) && VaultPath(relative) != nil {
                guard let there = try standing(relative, under: destination), digest(there) == shown else { continue }
                do { try disk.removeItem(at: url(of: relative, under: destination)) } catch { throw Failure.unwritable(relative) }
                outcome.removed.append(relative)
            }
        }
        if let baseline {
            try place(baseline, at: baselineName, under: destination)
            outcome.baseline = true
        }
        outcome.skipped.sort()
        outcome.known.sort()
        outcome.copied.sort()
        outcome.identical.sort()
        return outcome
    }

    /// What the destination holds at a name; nil where nothing is there. One that is there, or whose
    /// placeholder is, and cannot be read has not arrived, and is never taken for nothing.
    private static func standing(_ relative: String, under root: URL) throws -> Data? {
        let file = url(of: relative, under: root), path = file.path(percentEncoded: false)
        if let data = FileManager.default.contents(atPath: path) { return data }
        let placeholder = file.deletingLastPathComponent().appendingPathComponent(".\(file.lastPathComponent).icloud")
        guard FileManager.default.fileExists(atPath: path)
                || FileManager.default.fileExists(atPath: placeholder.path(percentEncoded: false)) else { return nil }
        throw Failure.notArrived(relative)
    }

    /// What stands in the destination in the way of a name: a folder where the memory has a
    /// file, or a file where one of the memory's folders has to go.
    ///
    /// `FileManager.contents(atPath:)` answers nil for a folder exactly as it does for a name
    /// with nothing at it, so the read the copy makes cannot tell a collision from a clear name
    /// and the collision surfaces as a write that throws, naming the file being carried rather
    /// than the name it hit. This is the look that tells them apart before anything is written.
    /// No conflict copy is made for either: a copy is a second file beside the first, and a
    /// folder is not a file to stand beside.
    private static func obstruction(to relative: String, under root: URL) -> Failure? {
        let components = relative.split(separator: "/").map(String.init)
        var walked = root
        for (index, component) in components.enumerated() {
            walked = walked.appendingPathComponent(component)
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: plainPath(walked),
                                                 isDirectory: &isFolder) else { return nil }
            let name = components[...index].joined(separator: "/")
            if index == components.count - 1 {
                if isFolder.boolValue { return .obstructed(name, .folderInTheNewHome) }
            } else if !isFolder.boolValue {
                return .obstructed(name, .fileInTheNewHome)
            }
        }
        return nil
    }

    /// A conflict copy of `origin` already in the destination whose bytes are the ones being
    /// carried: this transfer's own work from an attempt that stopped before the commit.
    private static func copyAlreadyThere(of origin: VaultPath, holding data: Data,
                                         among taken: Set<VaultPath>, under destination: URL) -> VaultPath? {
        taken.sorted().first { candidate in
            guard ConflictCopy.isCopy(candidate, of: origin) else { return false }
            return FileManager.default.contents(atPath: url(of: candidate.string, under: destination)
                .path(percentEncoded: false)) == data
        }
    }

    /// Writes one file and reads it back, so the bytes that are there are the bytes that were
    /// meant. `Data.write` reports what the file system accepted, which is not the same as what a
    /// later read of an iCloud Drive folder returns.
    private static func place(_ data: Data, at relative: String, under root: URL, dated date: Date? = nil) throws {
        let file = url(of: relative, under: root)
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
            if let date { try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path(percentEncoded: false)) }
        } catch {
            throw Failure.unwritable(relative)
        }
        guard let back = FileManager.default.contents(atPath: file.path(percentEncoded: false)),
              digest(back) == digest(data) else {
            throw Failure.unverified(relative)
        }
    }

    private static func date(of file: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false)))?[.modificationDate] as? Date
    }

    /// To the second, which is what an agent's date is kept to (`ThingAgent.changed`).
    private static func second(of file: URL) -> Int? { date(of: file).map { Int($0.timeIntervalSince1970.rounded(.down)) } }

    /// What is said of an agent where a keep cut off left it: waiting, with its transcript in place.
    private static func waiting(for about: String, under root: URL) -> URL? {
        let file = url(of: about, under: root), folder = file.deletingLastPathComponent()
        guard ThingAgent.isKept(about), let id = ThingAgent.id(ofAbout: file.lastPathComponent) else { return nil }
        let waiting = folder.appendingPathComponent(ThingAgent.waiting(id))
        // The walk leaves a hidden name out, so that this is a file and no link is looked at here.
        guard (try? FileManager.default.attributesOfItem(atPath: waiting.path(percentEncoded: false)))?[.type] as? FileAttributeType == .typeRegular,
              let date = second(of: waiting), date == second(of: folder.appendingPathComponent(ThingAgent.transcript(id))) else { return nil }
        return waiting
    }

    /// What one folder holds: the files to carry, and the names left alone.
    ///
    /// Only a regular file is carried. A symbolic link is refused rather than followed — one
    /// inside a vault can point anywhere the app can read, and copying through it would carry a
    /// file the person never put in their memory into the folder their memory now lives in — and
    /// so is anything else that is not a plain file. A hidden name is somebody else's business,
    /// Obsidian's `.obsidian` most of all, and the exceptions are this mirror's own baseline and the
    /// transcripts of a Thing's agents.
    static func entries(in root: URL) -> (files: [String], skipped: [String]) {
        var files: [String] = []
        var skipped: [String] = []
        let base = plainPath(root)
        guard let walk = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey],
            options: []) else { return ([], []) }
        for case let found as URL in walk {
            let full = plainPath(found)
            guard full.hasPrefix(base + "/") else { continue }
            let relative = String(full.dropFirst(base.count + 1))
            let values = try? found.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey,
                                                             .isSymbolicLinkKey])
            let name = found.lastPathComponent
            if name.hasPrefix(".") {
                if values?.isDirectory == true, name != ".topo", !ThingAgent.isFolder(relative) { walk.skipDescendants() }
                if relative != baselineName, values?.isDirectory != true { skipped.append(relative) }
                continue
            }
            if values?.isDirectory == true { continue }
            // Not a folder and not a plain file: a link, a socket, a device. The walk said where
            // to look; what is there is the resource values' to say.
            guard values?.isRegularFile == true, values?.isSymbolicLink != true else {
                skipped.append(relative)
                continue
            }
            files.append(relative)
        }
        return (files.sorted(), skipped)
    }

    /// Every vault path the folder already holds, which is what a conflict copy avoids.
    static func vaultPaths(in root: URL) -> [VaultPath] {
        entries(in: root).files.compactMap(VaultPath.init)
    }

    /// A URL's path with nothing dressing it up: no percent escapes, no trailing slash a
    /// directory URL carries, so one path is a prefix of another exactly when its folder holds
    /// the other.
    private static func plainPath(_ url: URL) -> String {
        var path = url.standardizedFileURL.path(percentEncoded: false)
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }

    private static func url(of relative: String, under root: URL) -> URL {
        relative.split(separator: "/").reduce(root) { $0.appendingPathComponent(String($1)) }
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
