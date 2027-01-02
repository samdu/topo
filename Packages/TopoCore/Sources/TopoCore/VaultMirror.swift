import CryptoKit
import Foundation

/// A directory on disk holding the vault's files, kept in step with the
/// store both ways: what the store gains appears on disk, and what changes
/// on disk becomes a revision.
///
/// The point of it is that the memory is an ordinary folder of markdown.
/// Obsidian opens it as a vault, the hub's Claude reads and edits it as
/// files, and neither knows about CloudKit; a sync is what carries their
/// work to the other devices and brings back what those devices did.
///
/// A local change continues from the revisions the last sync left in this
/// folder, never from whatever the store holds at the moment of the push.
/// The person edited what they could see, so a revision written on another
/// device since then is concurrent with their edit and has to stay that
/// way: naming it as a parent would say this edit replaces it, and it would
/// go without ever having been read. That is what makes a conflict here a
/// copy in the folder rather than something quietly lost.
///
/// Hidden files are left alone in both directions — Obsidian's own
/// `.obsidian` folder, and this mirror's `.topo/mirror.json`, are local to
/// the machine they are on. So is anything at a path a vault cannot hold,
/// which is reported rather than written.
///
/// Conflict copies are the store's reading of a fork rather than files of
/// their own, so a person's answer to one is expressed against the file it
/// is a copy of: editing a conflict copy writes its text to that file and
/// resolves the fork, and deleting one resolves the fork the other way, in
/// favour of what the file already says. A folder holding several answers
/// for one file writes one revision of it, the most particular of them.
///
/// The folder belongs to whoever else can reach it — Files, an editor that
/// opened it in place, the hub's Claude — so every touch of it goes through
/// `NSFileCoordinator`, and a sync that has just spent a network round trip
/// reading the store reads each file it is about to change again before it
/// changes it. Text that is not what the scan saw is an edit made meanwhile:
/// it becomes a revision continuing from the heads this folder has seen, and
/// what the store holds lands beside it as a conflict copy or as the file, by
/// the ordinary rule. Nothing a person wrote is overwritten by a download.
///
/// Cancellation is honoured before every mutation, not at a fence or two: before
/// each revision written to the store, before each file written or taken off disk,
/// and before the state is saved. A sync outliving what asked for it — a sign-out,
/// most of all — stops at the last thing it did rather than finishing the round.
public actor VaultMirror {
    public struct Report: Sendable, Equatable {
        /// Files created or changed on disk from the store.
        public var written: [VaultPath] = []
        /// Files taken off disk because the store no longer has them.
        public var removed: [VaultPath] = []
        /// Local edits and additions written to the store.
        public var pushed: [VaultPath] = []
        /// Local removals written to the store.
        public var deleted: [VaultPath] = []
        /// Things in the directory a vault cannot hold, left where they are.
        public var skipped: [String] = []
        /// Why each of those was left, by name. A folder that will not sync is a question
        /// about one file, and this is the answer the diagnostics row carries.
        public var reasons: [String: String] = [:]
        /// How many of the memory's files the folder holds at the end of the pass — the ones
        /// this pass wrote or found already saying what the store says, so a file it was
        /// refused is not counted. What "the vault has more than a handful in it" is read from.
        public var files = 0

        public var isEmpty: Bool {
            written.isEmpty && removed.isEmpty && pushed.isEmpty && deleted.isEmpty
        }
    }

    /// What one sync left behind: the digest of every file it wrote, so an
    /// edit made since is told from a file this mirror put there, and the
    /// heads each path stood at, which is what the next sync's local
    /// changes continue from.
    private struct State: Sendable {
        var files: [VaultPath: String] = [:]
        var heads: [VaultPath: [NoteRef]] = [:]
    }

    /// What the folder is asking for one file to become. The order is what
    /// happens when it holds more than one answer for the same file: text
    /// a person wrote beats text they left alone, the file itself beats a
    /// copy of it, and either beats an answer about whether the file is
    /// there at all.
    private enum Resolution: Comparable {
        case edited(String)         // the file itself was written
        case editedCopy(String)     // a copy of it was written
        case removed                // the file itself was taken away
        case copyRemoved(String?)   // a copy was taken away; keep what the file says

        var rank: Int {
            switch self {
            case .edited: 0
            case .editedCopy: 1
            case .removed: 2
            case .copyRemoved: 3
            }
        }

        static func < (a: Resolution, b: Resolution) -> Bool { a.rank < b.rank }
    }

    public let directory: URL
    private let store: MemoryStore
    private let device: DeviceID
    private let disk = FileManager.default
    private var writer: NoteWriter?
    private var synced: State?
    /// Told of every coordinated access this mirror asks for, on the coordination queue and
    /// before the coordinator is asked: the URL and whether it is a read. Nothing but a test
    /// sets it, to know that a sync is parked behind another accessor rather than guess.
    private let asking: (@Sendable (URL, Bool) -> Void)?

    public init(directory: URL, store: MemoryStore, device: DeviceID) {
        self.init(directory: directory, store: store, device: device, asking: nil)
    }

    init(directory: URL, store: MemoryStore, device: DeviceID, asking: (@Sendable (URL, Bool) -> Void)?) {
        self.directory = directory
        self.store = store
        self.device = device
        self.asking = asking
    }

    /// Pushes what changed on disk, then writes back what the store holds.
    ///
    /// Throws `incompleteVault` rather than act on a read with holes: a
    /// path whose revisions are not all visible could be forked by a write
    /// that never saw them, and a file could be removed from disk that the
    /// store does hold. Sync again once the read is whole.
    @discardableResult
    public func sync(at now: Date = Date()) async throws -> Report {
        // Before anything is made, because making the folder is already a change to the
        // person's device: a sync cancelled before it ran — a sign-out between the cue and the
        // pass — leaves a phone with no folder rather than an empty one nothing will fill.
        try Task.checkCancellation()
        try await makeFolder()
        // And then what a killed pass left behind, which is this mirror's own mess and nobody
        // else's, taken away before a look at the folder that would not see it.
        try await sweepScratch()
        try await finishDeletions()
        var report = Report()
        let scan = try await scan()
        report.skipped = scan.skipped
        report.reasons = scan.reasons
        var previous: State
        if let synced { previous = synced } else { previous = try await loadState() }
        var onDisk = scan.files
        // The heads this folder has been shown, which is what a local change continues
        // from. A push of its own moves them on: the revision it just wrote from them
        // is where this folder now stands.
        var seen = previous.heads

        var vault = try await read()
        // First, so that what is left of a deleted Thing is not taken for the person's edits.
        try await settleDeletions(onDisk: &onDisk, previous: &previous, vault: &vault, unreadable: scan.unreadable, report: &report, at: now)
        seen = previous.heads
        var wanted = resolutions(onDisk: onDisk, previous: previous, vault: vault,
                                 unreadable: scan.unreadable)
        if !wanted.isEmpty {
            let push = try await push(wanted, seen: seen, at: now)
            (vault, seen) = (push.vault, push.seen)
            report.pushed += push.pushed
            report.deleted += push.deleted
        }

        // Writing the store back is where somebody else's save is lost, so the check that
        // the folder still holds what the scan saw is made inside the same coordinated
        // write that would replace it, never before it: a save landing between a look and
        // a write is exactly the case, and only the coordinator can hold that window shut.
        // What the write finds instead is somebody's edit — or their deletion — and both
        // are theirs to keep, so the round is spent making a revision of it and the next
        // one writes the store back around it.
        var state = State()
        for round in 0...4 {
            let applied = try await applyToDisk(vault: vault, onDisk: onDisk, previous: previous)
            onDisk = applied.onDisk
            state = applied.state
            report.written += applied.written
            report.removed += applied.removed
            report.skipped += applied.skipped
            report.reasons.merge(applied.reasons) { _, new in new }
            let late = Set(applied.lateEdits.keys).union(applied.lateRemovals)
            guard round < 4, !late.isEmpty else { break }
            for (path, text) in applied.lateEdits { onDisk[path] = text }
            for path in applied.lateRemovals { onDisk[path] = nil }
            wanted = resolutions(onDisk: onDisk, previous: previous, vault: vault,
                                 unreadable: scan.unreadable, only: late)
            guard !wanted.isEmpty else { break }
            let push = try await push(wanted, seen: seen, at: now)
            (vault, seen) = (push.vault, push.seen)
            report.pushed += push.pushed
            report.deleted += push.deleted
        }

        // The last thing a pass does, and the first thing the next one stands on: a baseline
        // written for work a cancellation stopped is a pass claiming to have shown the folder
        // what it never wrote.
        try Task.checkCancellation()
        synced = state
        try await save(state)
        // A link both scanned and written to is one thing in the way, and a file a round
        // wrote and the round after left alone is one thing written.
        report.skipped = Array(Set(report.skipped)).sorted()
        report.reasons = report.reasons.filter { report.skipped.contains($0.key) }
        report.written = Array(Set(report.written)).sorted()
        report.removed = Array(Set(report.removed)).sorted()
        report.pushed = Array(Set(report.pushed)).sorted()
        report.deleted = Array(Set(report.deleted)).sorted()
        report.files = state.files.count
        return report
    }

    /// The folder itself, made if it is not there. Coordinated like every other change to it:
    /// an editor holding the vault path — a folder it has open, or is making itself — is waited
    /// out and told, rather than having a folder appear underneath it.
    private func makeFolder() async throws {
        // A folder that is already there is nothing to make, and the look that says so decides
        // only whether to ask for the coordination — never what happens inside it. Making one
        // is still a coordinated write, and one made and taken away between this look and the
        // next pass is made by that pass.
        guard !FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)) else { return }
        _ = try await Self.coordinated(directory, reading: false,
                                       options: NSFileCoordinator.WritingOptions.forMerging.rawValue, asking: asking) { url, cancellation -> Bool in
            try cancellation.check()
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return true
        }
    }

    /// Takes away the scratch names a killed pass left behind. Its own coordinated write, not
    /// something done inside the scan's read: taking a name out of the folder is a change to it
    /// whoever else has it open is owed, and every one of them is a mutation with the
    /// cancellation read immediately before it. Hidden names are what the scan skips, so nothing
    /// else would ever take these away.
    private func sweepScratch() async throws {
        _ = try await Self.coordinated(directory, reading: false,
                                       options: NSFileCoordinator.WritingOptions.forMerging.rawValue, asking: asking) { url, cancellation -> Bool in
            guard let walk = FileManager.default.enumerator(at: url,
                                                            includingPropertiesForKeys: [.isDirectoryKey],
                                                            options: []) else { return true }
            for case let found as URL in walk {
                let name = found.lastPathComponent
                guard name.hasPrefix(".") else { continue }
                guard name.hasPrefix(Self.scratchPrefix) else {
                    if (try? found.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                        walk.skipDescendants()
                    }
                    continue
                }
                try cancellation.check()
                if let folder = try self.openFolder(of: found) {
                    _ = unlinkat(folder, name, 0)
                    close(folder)
                }
            }
            return true
        }
    }

    /// One pass over the disk: what the store holds written into the folder, what it no
    /// longer holds taken out, and what somebody else did to the folder meanwhile found
    /// rather than flattened.
    private struct Applied {
        var state = State()
        var onDisk: [VaultPath: String]
        var written: [VaultPath] = []
        var removed: [VaultPath] = []
        var skipped: [String] = []
        /// Why each skipped name was left alone.
        var reasons: [String: String] = [:]
        /// Text found where the scan's text should have been.
        var lateEdits: [VaultPath: String] = [:]
        /// Files somebody took away while this sync was running.
        var lateRemovals: [VaultPath] = []
    }

    private func applyToDisk(vault: Vault, onDisk startingDisk: [VaultPath: String], previous: State) async throws -> Applied {
        var out = Applied(onDisk: startingDisk)
        // A deletion read since this pass settled them, or one this folder would not give way to: the
        // Thing's folder is as it was until the next pass has.
        let held = Self.unsettled(vault: vault, onDisk: startingDisk)
        func isHeld(_ path: VaultPath) -> Bool { held.contains { ThingDeletion.isOf($0, path) } }
        for (path, digest) in previous.files where isHeld(path) { out.state.files[path] = digest }
        for (path, heads) in previous.heads where isHeld(path) { out.state.heads[path] = heads }

        // Taking away what has gone comes first: a file the store no longer
        // holds may be standing exactly where a folder is now needed.
        for (path, _) in startingDisk.sorted(by: { $0.key < $1.key }) where vault.files[path] == nil && !isHeld(path) {
            let url = url(of: path)
            switch try await coordinatedRemove(url, expecting: out.onDisk[path]) {
            case .done:
                out.onDisk[path] = nil
                out.state.heads[path] = vault.heads(of: path)
                out.removed.append(path)
            case .gone:
                out.onDisk[path] = nil
                out.state.heads[path] = vault.heads(of: path)
            case .different(let text):
                out.lateEdits[path] = text
            case .blocked(let why):
                out.skipped.append(path.string)
                out.reasons[path.string] = why
            }
        }

        for file in vault.ordered where !isHeld(file.path) {
            if out.onDisk[file.path] == file.text {
                out.state.files[file.path] = digest(file.text)
                out.state.heads[file.path] = vault.heads(of: file.path)
                continue
            }
            let url = url(of: file.path)
            switch try await coordinatedReplace(url, expecting: out.onDisk[file.path], with: file.text) {
            case .done:
                out.onDisk[file.path] = file.text
                out.state.files[file.path] = digest(file.text)
                // Beside the digest, and only here: the heads a path stands at are what this
                // folder has been *shown*, so a write nobody could make is a revision nobody
                // saw. Recorded for a path the folder was refused, the person's next edit
                // there goes out as that revision's child — their words replacing words they
                // were never given the chance to read.
                out.state.heads[file.path] = vault.heads(of: file.path)
                out.written.append(file.path)
            case .gone:
                // Nothing was there and nothing is: the write was refused by the guard
                // above only in the cases it names, so this is somebody's deletion.
                out.onDisk[file.path] = nil
                out.lateRemovals.append(file.path)
            case .different(let text):
                out.onDisk[file.path] = text
                out.lateEdits[file.path] = text
            case .blocked(let why):
                // A link, or bytes nobody can read as text, standing where this file goes.
                // Somebody else's business, left alone and left out of the state.
                out.skipped.append(file.path.string)
                out.reasons[file.path.string] = why
            }
        }
        return out
    }

    /// What a coordinated mutation found where the scan had left something.
    private enum DiskOutcome {
        /// The folder held what the scan saw, so the mutation was made.
        case done
        /// The file is not there at all.
        case gone
        /// Somebody else's text is there.
        case different(String)
        /// Something that is not this vault's file to act on: a link, or bytes that are
        /// not text, and which of those it is. Left exactly as it is, and left out of the
        /// state, so the next sync looks again.
        case blocked(String)
    }

    /// Replaces a file with what the store holds — but only if the folder still holds what
    /// the scan saw. The comparison is made inside the coordinated write, so an editor's
    /// save either lands before this block and is found by it, or waits behind it and is
    /// what the next sync reads. Cancellation is judged in there too, next to the write
    /// itself: the wait for the coordinator is unbounded, and a sign-out during it is the
    /// case the check exists for.
    ///
    /// Everything in the block is done through a descriptor for the folder the file goes
    /// in, opened with no link resolved anywhere under the vault, so the comparison, the
    /// write and the file it lands as are all the same folder — the one that stood there
    /// when the block opened it, not whatever a path lookup would find each time.
    private func coordinatedReplace(_ url: URL, expecting: String?, with text: String, making: Bool = true) async throws -> DiskOutcome {
        try await Self.coordinated(url, reading: false,
                                   options: NSFileCoordinator.WritingOptions.forReplacing.rawValue, asking: asking) { url, cancellation in
            // Before the way down is made, which is a change to the person's folder like any
            // other: the coordinator's wait is unbounded and the sign-out may have happened
            // in it.
            guard let folder = try self.openFolder(of: url, creating: making, check: cancellation.check)
            else {
                guard !making, !FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path(percentEncoded: false))
                else { return DiskOutcome.blocked("the way down to it is not the vault's") }
                return DiskOutcome.gone
            }
            defer { close(folder) }
            let name = url.lastPathComponent
            switch self.reading(name, in: folder) {
            case .blocked(let why):
                return DiskOutcome.blocked(why)
            case .folder:
                // A folder standing where this file goes, left by the removals above or by
                // a sync that had it as a folder. It is made way for only while it is still
                // empty, and `rmdir` is what says so at the moment it matters: it refuses a
                // folder with anything in it, and what is in it is the person's — a draft
                // saved a moment ago is a file of theirs, not a folder in the way. One that
                // will not go is what the store's file collides with, and the vault shows
                // the two beside each other.
                try cancellation.check()
                guard unlinkat(folder, name, AT_REMOVEDIR) == 0 else {
                    return DiskOutcome.blocked("a folder of the person's is standing where it goes")
                }
                if expecting != nil { return DiskOutcome.gone }
            case .missing where expecting != nil:
                return DiskOutcome.gone
            case .missing:
                break
            case .text(let current) where current != expecting:
                return DiskOutcome.different(current)
            case .text:
                break
            }
            // Inside the coordination, with the bytes about to go down: waiting for another
            // app's access can take as long as that app likes, and a sync abandoned during
            // that wait has no business writing when its turn comes.
            try cancellation.check()
            guard try Self.place(Data(text.utf8), as: name, in: folder, check: cancellation.check)
            else { return DiskOutcome.blocked("could not be written") }
            return DiskOutcome.done
        }
    }

    /// Takes a file away, on the same terms: what is there has to be what the scan saw,
    /// and the name is taken out of the folder this block opened rather than off a path.
    private func coordinatedRemove(_ url: URL, expecting: String?) async throws -> DiskOutcome {
        try await Self.coordinated(url, reading: false,
                                   options: NSFileCoordinator.WritingOptions.forDeleting.rawValue, asking: asking) { url, cancellation in
            guard let folder = try self.openFolder(of: url) else {
                return DiskOutcome.blocked("the way down to it is not the vault's")
            }
            defer { close(folder) }
            let name = url.lastPathComponent
            switch self.reading(name, in: folder) {
            case .blocked(let why): return DiskOutcome.blocked(why)
            case .folder: return DiskOutcome.blocked("a folder of the person's is there now")
            case .missing: return DiskOutcome.gone
            case .text(let current) where current != expecting: return DiskOutcome.different(current)
            case .text: break
            }
            try cancellation.check()
            guard unlinkat(folder, name, 0) == 0 else { return DiskOutcome.blocked("could not be taken away") }
            return DiskOutcome.done
        }
    }

    /// A descriptor for the folder a file goes in, opened from the vault root with
    /// `O_NOFOLLOW_ANY`, which refuses a link at any component of the way down — not only
    /// at the last one. A folder swapped for a link above the file is the way out of the
    /// vault that an open of the file alone cannot refuse, and a path checked before the
    /// coordination is a path looked up again by every call after it; a descriptor is the
    /// folder itself, so what the block compares, writes and lands in cannot change under
    /// it. The root is opened by its own path — the way to it is the app's, and on a Mac
    /// it runs through links of the system's own — but never through a link standing where
    /// the vault goes. `nil` is a way down that is not the vault's, and the caller leaves
    /// the path alone.
    private nonisolated func openFolder(of url: URL, creating: Bool = false,
                                       check: () throws -> Void = {}) rethrows -> Int32? {
        let root = open(directory.path(percentEncoded: false), O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard root >= 0 else { return nil }
        guard let relative = wayDown(to: url.deletingLastPathComponent()) else {
            close(root)
            return nil
        }
        guard !relative.isEmpty else { return root }
        if creating {
            // The way down is made one name at a time through the descriptor above it, so
            // that a folder somebody has swapped for a link is never the folder a name is
            // made in: `mkdir -p` on a path would make the missing ones wherever the link
            // points, outside the vault, and then this open would refuse to use them.
            do {
                return try Self.makeWayDown(relative, from: root, check: check)
            } catch {
                close(root)
                throw error
            }
        }
        let folder = openat(root, relative, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY)
        close(root)
        return folder >= 0 ? folder : nil
    }

    /// Makes and opens each name of a way down in turn, through the descriptor above it, so
    /// that a folder somebody has swapped for a link is never the folder a name is made in:
    /// `mkdir -p` on a path would make the missing ones wherever the link points, outside the
    /// vault, and then the open after it would refuse to use them. `check` is read before every
    /// one of them, since each is a change to the person's folder and there may be several.
    /// Takes `root` over, closing it on the way whether it gets there or not.
    static func makeWayDown(_ relative: String, from root: Int32, check: () throws -> Void) rethrows -> Int32? {
        var above = root
        for name in relative.split(separator: "/").map(String.init) {
            do {
                try check()
            } catch {
                close(above)
                throw error
            }
            _ = mkdirat(above, name, 0o700)
            let next = openat(above, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            close(above)
            guard next >= 0 else { return nil }
            above = next
        }
        return above
    }

    /// The way from the vault root down to a folder, as the names to open one after another,
    /// or `nil` for a folder that is not under the root at all. The names are taken as they
    /// are written, never as they resolve, since resolving is exactly what the open below
    /// refuses to do; only when a path does not read as the vault's at all are both resolved
    /// and compared, because the coordinator can hand the same folder back under another
    /// name — `/private/var` for `/var` — and that is not a link anybody put there.
    private nonisolated func wayDown(to folder: URL) -> String? {
        func under(_ inside: String, _ root: String) -> String? {
            if inside == root { return "" }
            guard inside.hasPrefix(root + "/") else { return nil }
            return String(inside.dropFirst(root.count + 1))
        }
        if let plain = under(plainPath(folder), plainPath(directory)) { return plain }
        return under(plainPath(folder.resolvingSymlinksInPath()),
                     plainPath(directory.resolvingSymlinksInPath()))
    }

    /// A URL's path with nothing dressing it up: no percent escapes, no trailing slash a
    /// directory URL carries, so one path is a prefix of another exactly when its folder
    /// holds the other.
    private nonisolated func plainPath(_ url: URL) -> String {
        var path = url.standardizedFileURL.path(percentEncoded: false)
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }

    /// The text as a file of that name in that folder, landed the way an editor's save is:
    /// written whole beside it and renamed over it, so nobody ever reads half of it. Both
    /// steps are made through the folder's descriptor, so no part of the way to the file is
    /// resolved again at the moment it is written.
    static func place(_ data: Data, as name: String, in folder: Int32,
                      check: () throws -> Void = {}) rethrows -> Bool {
        let temporary = Self.scratchPrefix + UUID().uuidString
        let descriptor = openat(folder, temporary, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else { return false }
        var bytes = Array(data)
        var written = 0
        var wrote = true
        while written < bytes.count && wrote {
            let count = bytes.withUnsafeMutableBytes { buffer -> Int in
                guard let base = buffer.baseAddress else { return 0 }
                return write(descriptor, base.advanced(by: written), buffer.count - written)
            }
            if count > 0 { written += count } else { wrote = false }
        }
        if wrote { wrote = fsync(descriptor) == 0 }
        close(descriptor)
        // The rename is the write: until it, nothing of the person's has changed and the
        // scratch is this mirror's own, swept by the next pass. So the cancellation is read
        // here too, and not only before the bytes were made.
        // Left where it is rather than tidied away, because tidying is a change to the folder
        // too and this pass is over: the scratch is this mirror's own and the next pass sweeps
        // it, which is the one place that takes anything away for a reason other than the
        // store.
        try check()
        guard wrote, renameat(folder, temporary, folder, name) == 0 else {
            _ = unlinkat(folder, temporary, 0)
            return false
        }
        return true
    }

    /// What is at a path right now.
    private enum Reading {
        case text(String)
        case missing
        /// A folder of the person's, standing where a file of the store's goes.
        case folder
        /// A link, or bytes that are not text, and which of those it is.
        case blocked(String)
    }

    /// A file's text as it stands, read inside a coordination this actor already holds —
    /// which is why it coordinates nothing of its own: a second coordination of the same
    /// item from inside the first is a deadlock.
    ///
    /// Opened from the folder's own descriptor with `O_NOFOLLOW`, and that is the whole
    /// point of it: the guard the scan makes is made again here, in the same breath as
    /// opening the file, and the way down to it was refused a link of its own when the
    /// folder was opened. A link swapped in where the scan saw a file is refused by this
    /// open, so a file from wherever it points can never be read as this folder's and
    /// written into the memory — which a check made before the coordination, on a path
    /// every call after it looks up again, cannot promise.
    /// The same read, from the vault root down: every name on the way refuses a link, so a
    /// file the walk found is read as the vault's only if all of it is the vault's.
    private nonisolated func reading(_ relative: String) -> Reading {
        let root = open(directory.path(percentEncoded: false), O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard root >= 0 else { return .missing }
        defer { close(root) }
        return reading(relative, in: root, options: O_NOFOLLOW_ANY)
    }

    private nonisolated func reading(_ name: String, in folder: Int32, options: Int32 = O_NOFOLLOW) -> Reading {
        let descriptor = openat(folder, name, O_RDONLY | options)
        guard descriptor >= 0 else {
            // ELOOP is the link; ENOENT and ENOTDIR are nothing there. Anything else — no
            // permission, a device that has gone — is not this folder's file either.
            let failure = errno
            return failure == ENOENT || failure == ENOTDIR ? .missing
                : .blocked("could not be opened (errno \(failure))")
        }
        defer { close(descriptor) }
        var status = stat()
        guard fstat(descriptor, &status) == 0 else { return .blocked("could not be looked at (errno \(errno))") }
        if status.st_mode & S_IFMT == S_IFDIR { return .folder }
        guard status.st_mode & S_IFMT == S_IFREG else { return .blocked("is not a plain file") }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
        // `readToEnd` answers nil at the end of the file, which an empty file is from the start,
        // so an empty note — every note Obsidian has just made — is no text rather than no read.
        let data: Data
        do {
            // A picture is told by how it begins, so a long one is not read whole at every scan.
            let head = try handle.read(upToCount: Self.headBytes) ?? Data()
            guard Self.beginsAsText(head) else { return .blocked("\(Self.notText) (\(status.st_size) bytes)") }
            data = try head + (handle.readToEnd() ?? Data())
        } catch {
            return .blocked("could not be read: \(error)")
        }
        guard let text = String(data: data, encoding: .utf8) else {
            return .blocked("\(Self.notText) (\(data.count) bytes)")
        }
        return .text(text)
    }

    private static let notText = "is not UTF-8 text"
    private static let headBytes = 64 * 1024

    /// Whether `head` could be the start of UTF-8 text: a character may be cut at its end.
    private static func beginsAsText(_ head: Data) -> Bool {
        (0...3).contains { String(data: head.dropLast($0), encoding: .utf8) != nil }
    }

    /// The size and date of the file at `relative`, by which a change to one that is not text is seen.
    private nonisolated func stamp(_ relative: String) -> String? {
        opened(relative) { _, status in "\(status.st_size) \(status.st_mtimespec.tv_sec).\(status.st_mtimespec.tv_nsec)" }
    }

    /// A plain file of the folder's, opened with no link followed; nil for anything else.
    private nonisolated func opened<T>(_ relative: String, _ body: (Int32, stat) throws -> T?) rethrows -> T? {
        let root = open(directory.path(percentEncoded: false), O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard root >= 0 else { return nil }
        defer { close(root) }
        let descriptor = openat(root, relative, O_RDONLY | O_NOFOLLOW_ANY)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var status = stat()
        guard fstat(descriptor, &status) == 0, status.st_mode & S_IFMT == S_IFREG else { return nil }
        return try body(descriptor, status)
    }

    /// The bytes of one file, whatever they are; nil when it is not there, is over `most`, or
    /// cannot be read.
    public func data(at path: VaultPath, most: Int) async throws -> Data? {
        try await coordinatedRead(url(of: path)) { _ in
            try self.opened(path.string) { descriptor, status in
                guard status.st_size <= most else { return nil }
                return try FileHandle(fileDescriptor: descriptor, closeOnDealloc: false).read(upToCount: most) ?? Data()
            }
        }
    }

    /// What the folder is asking the store for, by path: an edit, an answer
    /// to a fork, or a removal. `only`, when given, keeps it to those paths,
    /// which is what a revalidation round asks about.
    private func resolutions(onDisk: [VaultPath: String], previous: State, vault: Vault,
                             unreadable: Set<VaultPath> = [], only: Set<VaultPath>? = nil) -> [VaultPath: Resolution] {
        var wanted: [VaultPath: Resolution] = [:]
        // The filter is on the file that changed, not on the path a change is proposed
        // for: an edited conflict copy is an answer about the file it is a copy of.
        func propose(_ path: VaultPath, _ resolution: Resolution) {
            if let standing = wanted[path], standing <= resolution { return }
            wanted[path] = resolution
        }

        for (path, text) in onDisk.sorted(by: { $0.key < $1.key }) {
            if let only, !only.contains(path) { continue }
            guard previous.files[path] != digest(text) else { continue }  // this mirror wrote it
            let file = vault.files[path]
            if file?.text == text { continue }                            // the store already says this
            // Only a copy this folder was actually given is an answer to a
            // fork; a file the person made that happens to sit where one
            // would go is a file, and becomes a revision of its own.
            if let file, file.isConflictCopy, previous.files[path] != nil {
                propose(file.origin, .editedCopy(text))
            } else {
                propose(path, .edited(text))
            }
        }
        for path in previous.files.keys.sorted() where onDisk[path] == nil {
            if let only, !only.contains(path) { continue }
            // Missing from the scan is how a deletion is told from everything else, so a file
            // that is there and unreadable must not reach here as an absence.
            if unreadable.contains(path) { continue }
            guard let file = vault.files[path] else { continue }
            if file.isConflictCopy {
                propose(file.origin, .copyRemoved(vault.files[file.origin]?.text))
            } else {
                propose(path, .removed)
            }
        }
        return wanted
    }

    /// What one round of pushing left: the store as it stands after it, the
    /// heads this folder has now seen, and what was written.
    private struct Push {
        var vault: Vault
        var seen: [VaultPath: [NoteRef]]
        var pushed: [VaultPath] = []
        var deleted: [VaultPath] = []
    }

    private func push(_ wanted: [VaultPath: Resolution], seen: [VaultPath: [NoteRef]],
                      at now: Date) async throws -> Push {
        let writer = try await noteWriter()
        var vault = try await read()
        var out = Push(vault: vault, seen: seen)
        for path in wanted.keys.sorted() {
            // The heads this folder was shown, not the heads the store holds
            // now: anything written elsewhere since is concurrent with what
            // the person did here.
            let parents = out.seen[path] ?? []
            vault = try await read()
            // Before each write of its own, not once for the lot: a sync abandoned
            // between two revisions writes only the ones it had already written.
            try Task.checkCancellation()
            switch wanted[path]! {
            case .edited(let text), .editedCopy(let text), .copyRemoved(.some(let text)):
                // A revision that says what the store already says, from
                // where it already is, and settles no fork, is nothing.
                if vault.files[path]?.text == text, !vault.isForked(path),
                   Set(parents) == Set(vault.heads(of: path)) { continue }
                let note = try await writer.write(text, to: path, after: parents, continuing: vault, at: now)
                out.seen[path] = [note.ref]
                out.pushed.append(path)
            case .removed, .copyRemoved(.none):
                guard !vault.heads(of: path).isEmpty else { continue }
                let note = try await writer.delete(path, after: parents, continuing: vault, at: now)
                out.seen[path] = [note.ref]
                out.deleted.append(path)
            }
        }
        out.vault = try await read()
        return out
    }

    /// What is at one path in the folder right now, read the way everything else in the folder
    /// is read: inside a coordination, and through a descriptor opened from the vault root one
    /// name at a time, so no link on the way down is followed and a link swapped in where a file
    /// was is refused rather than read.
    ///
    /// It is here rather than at the caller because that is the whole point: the folder is shared
    /// with Files, with whatever editor has it open and with this mirror, and a read of it taken
    /// outside the coordination is half a file whenever somebody is halfway through saving one.
    /// A caller wanting a file of the vault's that is not a note — `look.json` — asks for it here.
    ///
    /// Call it between syncs and not during one: the coordination this takes is its own, and an
    /// actor's method running while `sync` is suspended inside a coordination of its own is two
    /// accessors of one folder from one process.
    public func contents(at path: VaultPath) async throws -> Contents {
        let relative = path.string
        let outcome = try await coordinatedRead(url(of: path)) { _ in self.reading(relative) }
        switch outcome {
        case .text(let text): return .text(text)
        case .missing: return .missing
        case .folder: return .blocked("is a folder")
        case .blocked(let why): return .blocked(why)
        }
    }

    /// What one path in the folder holds. A file that is not there is not a failure — it is a
    /// document nobody has written — and one that cannot be read says why rather than reading as
    /// an absence.
    public enum Contents: Sendable, Equatable {
        case text(String)
        case missing
        case blocked(String)
    }

    /// Every text file under one folder of the vault, by its path, read as `contents(at:)` reads
    /// one: inside a coordination, with no link followed, and beside them the names that hold
    /// something this could not read, which are not absences, among them those that are files but
    /// not text (`others`), each with a stamp that changes as it does. Hidden names are left out,
    /// and a folder that is not there holds nothing. `changed` is when each file was last written on
    /// this device, which for one that was synced is when it came.
    public func texts(under folder: VaultPath) async throws
        -> (files: [VaultPath: String], unreadable: Set<VaultPath>, others: [VaultPath: String], changed: [VaultPath: Date]) {
        try await coordinatedRead(url(of: folder)) { _ in
            let scan = try self.walkTree(under: folder)
            var changed: [VaultPath: Date] = [:]
            for path in [scan.files.keys.map { $0 }, scan.others.keys.map { $0 }].joined() {
                changed[path] = self.opened(path.string) { _, status in
                    Date(timeIntervalSince1970: TimeInterval(status.st_mtimespec.tv_sec) + TimeInterval(status.st_mtimespec.tv_nsec) / 1e9)
                }
            }
            return (scan.files, scan.unreadable, scan.others, changed)
        }
    }

    // MARK: A Thing deleted for good

    private static let gonePrefix = ".topo-gone-"
    /// In a folder on its way out, what is to be said beside it: one with this still in it was cut off.
    private static let unsaid = ".topo-deleting"

    /// Deletes a Thing: its folder is renamed out of the way, which is the moment it is deleted, and it is
    /// said so where it was. All that is in `things/<slug>/` from then on is another Thing's. False when
    /// it could not be, and then it is as it was.
    public func deleteThing(_ slug: String, at now: Date = Date()) async throws -> Bool {
        guard let path = ThingDeletion.path(of: slug) else { return false }
        return try await setAside(slug, saying: ThingDeletion(at: now).text, at: path)
    }

    private func setAside(_ slug: String, saying text: String, at said: VaultPath) async throws -> Bool {
        try await inThings { things, cancellation in
            try cancellation.check()
            let gone = Self.gonePrefix + slug + "-" + UUID().uuidString
            var status = stat()
            let isThere = fstatat(things, slug, &status, AT_SYMLINK_NOFOLLOW) == 0
            if isThere {
                let folder = openat(things, slug, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                if folder >= 0 {
                    _ = Self.place(Data(text.utf8), as: Self.unsaid, in: folder)
                    close(folder)
                }
                guard renameat(things, slug, things, gone) == 0 else { return false }
            }
            guard Self.place(Data(text.utf8), as: said.name, in: things) else {
                if isThere { renameat(things, gone, things, slug) }
                return false
            }
            if isThere { Self.empty(gone, in: things) }
            return true
        } ?? false
    }

    /// Says what a deletion that was cut off had not, and takes away what one left. What will not go is
    /// hidden and no part of the vault, and is tried again each time.
    private func finishDeletions() async throws {
        _ = try await inThings { things, cancellation in
            for name in Self.names(in: things) where name.hasPrefix(Self.gonePrefix) {
                try cancellation.check()
                let slug = String(name.dropFirst(Self.gonePrefix.count).dropLast(37))
                let folder = openat(things, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                if folder >= 0 {
                    defer { close(folder) }
                    if let said = ThingDeletion.path(of: slug), case .text(let text) = self.reading(Self.unsaid, in: folder), ThingDeletion(path: said, text: text) != nil {
                        guard Self.place(Data(text.utf8), as: said.name, in: things) else { continue }
                        _ = unlinkat(folder, Self.unsaid, 0)
                    }
                }
                Self.empty(name, in: things)
            }
        }
    }

    /// Nil with no `things/`, or a link where it goes.
    private func inThings<T: Sendable>(_ body: @escaping @Sendable (Int32, Cancellation) throws -> T) async throws -> T? {
        guard let folder = VaultPath(Thing.folder) else { return nil }
        return try await Self.coordinated(url(of: folder), reading: false,
                                          options: NSFileCoordinator.WritingOptions.forMerging.rawValue, asking: asking) { url, cancellation in
            guard let things = try self.openFolder(of: url.appendingPathComponent("any"), check: cancellation.check) else { return nil }
            defer { close(things) }
            return try body(things, cancellation)
        }
    }

    private static func names(in folder: Int32) -> [String] {
        let other = openat(folder, ".", O_RDONLY | O_DIRECTORY)
        guard other >= 0 else { return [] }
        guard let list = fdopendir(other) else { close(other); return [] }
        defer { closedir(list) }
        var names: [String] = []
        while let entry = readdir(list) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) { String(cString: $0) } }
            if name != ".", name != ".." { names.append(name) }
        }
        return names
    }

    /// Takes a folder away with all in it, following no link, its note of what is unsaid first. As much as will go.
    private static func empty(_ name: String, in folder: Int32) {
        if unlinkat(folder, name, 0) == 0 { return }
        var inside = openat(folder, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        if inside < 0 {
            // One nobody may read, which the guest can make.
            guard fchmodat(folder, name, 0o700, AT_SYMLINK_NOFOLLOW) == 0 else { return }
            inside = openat(folder, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        }
        guard inside >= 0 else { return }
        _ = fchmod(inside, 0o700)
        _ = unlinkat(inside, unsaid, 0)
        for one in names(in: inside) { empty(one, in: inside) }
        close(inside)
        _ = unlinkat(folder, name, AT_REMOVEDIR)
    }

    /// The Things whose deletion the store tells of and the folder does not.
    private static func unsettled(vault: Vault, onDisk: [VaultPath: String]) -> Set<String> {
        Set(ThingDeletion.read(vault.files.mapValues(\.text)).keys.filter { slug in
            guard let path = ThingDeletion.path(of: slug) else { return false }
            return onDisk[path] != vault.files[path]?.text
        })
    }

    /// Brings the deletions the folder and the store tell of into step. No clock has a part in it:
    /// - One the folder has and the store has not was made here. What is in the folder now came after it; every
    ///   head the store has of the Thing came before, and is ended.
    /// - One the store has and the folder never had is of the Thing that is in the folder, which goes.
    /// - Two made apart are of the same Thing, and what either device has now came after.
    private func settleDeletions(onDisk: inout [VaultPath: String], previous: inout State, vault: inout Vault,
                                 unreadable: Set<VaultPath>, report: inout Report, at now: Date) async throws {
        let stored = vault.files.mapValues(\.text)
        for slug in Set(ThingDeletion.read(onDisk).keys).union(ThingDeletion.read(stored).keys).sorted() {
            guard let path = ThingDeletion.path(of: slug), !unreadable.contains(path) else { continue }
            let here = onDisk[path].flatMap { ThingDeletion(path: path, text: $0) == nil ? nil : $0 }
            let there = stored[path].flatMap { ThingDeletion(path: path, text: $0) == nil ? nil : $0 }
            let isKnown = here.map { previous.files[path] == digest($0) } ?? (previous.files[path] != nil)
            let heads = vault.heads(of: path), known = previous.heads[path] ?? []

            /// What the folder was shown of the Thing before is of another one. With a file of the new one
            /// in the store already, what is here is beside it and not after it.
            func begin() {
                for path in previous.files.keys where ThingDeletion.isOf(slug, path) { previous.files[path] = nil }
                for path in Set(previous.heads.keys).union(vault.knownPaths) where ThingDeletion.isOf(slug, path) {
                    previous.heads[path] = vault.heads(of: path).contains { vault.notes[$0]?.isDeleted == false } ? nil : vault.heads(of: path)
                }
            }
            func stand(_ text: String) {
                onDisk[path] = text
                previous.files[path] = digest(text)
                previous.heads[path] = vault.heads(of: path)
            }

            switch (here, there) {
            case (let here?, let there) where here != there && !isKnown && (there == nil || Set(heads) == Set(known)):
                for file in vault.knownPaths where ThingDeletion.isOf(slug, file) {
                    if try await end(file, heads: vault.heads(of: file), vault: &vault, at: now) { report.deleted.append(file) }
                }
                try Task.checkCancellation()
                _ = try await noteWriter().write(here, to: path, after: heads, continuing: vault, at: now)
                vault = try await read()
                report.pushed.append(path)
                begin()
                stand(here)
            case (let here?, let there?) where here == there:
                // Said, and the pass that said it was cut off before it kept what it had shown the folder.
                if !isKnown { begin(); stand(here) }
            case (let here?, let there?):
                let isLater = isKnown && heads.allSatisfy { head in known.allSatisfy { Self.isAfter(head, $0, in: vault) } }
                if isLater {
                    try await giveWay(slug, to: there, path: path, onDisk: &onDisk, previous: previous, vault: &vault, report: &report, at: now)
                } else if case .done = try await coordinatedReplace(url(of: path), expecting: here, with: there) {
                    onDisk[path] = there
                }
                guard onDisk[path] == there else { continue }
                if heads.count > 1 {
                    _ = try await noteWriter().write(there, to: path, after: heads, continuing: vault, at: now)
                    vault = try await read()
                }
                if isLater || !isKnown { begin() }
                stand(there)
            case (nil, let there?) where !isKnown:
                try await giveWay(slug, to: there, path: path, onDisk: &onDisk, previous: previous, vault: &vault, report: &report, at: now)
                guard onDisk[path] == there else { continue }
                begin()
                stand(there)
            default: break
            }
            guard there != nil || here != nil else { continue }
            // One pushed by a device that had not read of the deletion as it wrote.
            for file in vault.knownPaths where ThingDeletion.isOf(slug, file) {
                let ends = vault.notes.values.filter { $0.path == file && $0.isDeleted && $0.nonce.hasPrefix(Self.gonePrefix) }.map(\.ref)
                guard !ends.isEmpty else { continue }
                let stale = vault.heads(of: file).filter { head in vault.notes[head]?.isDeleted == false && !ends.contains { Self.isAfter(head, $0, in: vault) } }
                if try await end(file, heads: stale, vault: &vault, at: now) { report.deleted.append(file) }
            }
        }
        // What would not give way is neither sent nor written over.
        for slug in Self.unsettled(vault: vault, onDisk: onDisk) where previous.files[ThingDeletion.path(of: slug)!] == nil {
            for path in onDisk.keys where ThingDeletion.isOf(slug, path) { onDisk[path] = nil }
            for path in previous.files.keys where ThingDeletion.isOf(slug, path) { previous.files[path] = nil }
            report.skipped.append("\(Thing.folder)/\(slug)")
            report.reasons["\(Thing.folder)/\(slug)"] = "was deleted on another device and could not be taken away here"
        }
    }

    /// The folder's Thing goes, for a deletion it had not heard of, and so do the heads this folder stood at.
    private func giveWay(_ slug: String, to text: String, path: VaultPath, onDisk: inout [VaultPath: String], previous: State,
                         vault: inout Vault, report: inout Report, at now: Date) async throws {
        guard try await setAside(slug, saying: text, at: path) else { return }
        for file in onDisk.keys where ThingDeletion.isOf(slug, file) {
            onDisk[file] = nil
            report.removed.append(file)
        }
        onDisk[path] = text
        for file in vault.knownPaths where ThingDeletion.isOf(slug, file) {
            let mine = Set(previous.heads[file] ?? [])
            let stale = vault.heads(of: file).filter { mine.contains($0) && vault.notes[$0]?.isDeleted == false }
            if try await end(file, heads: stale, vault: &vault, at: now) { report.deleted.append(file) }
        }
    }

    /// Ends heads of one file, leaving any other as it is. Nothing for none that is live.
    private func end(_ path: VaultPath, heads: [NoteRef], vault: inout Vault, at now: Date) async throws -> Bool {
        let ending = Set(heads)
        guard ending.contains(where: { vault.notes[$0]?.isDeleted == false }) else { return false }
        try Task.checkCancellation()
        let others = vault.heads(of: path).compactMap { ending.contains($0) ? nil : vault.notes[$0] }.filter { !$0.isDeleted }
        let writer = try await noteWriter()
        if let newest = others.max(by: { ($0.at, $0.ref) < ($1.at, $1.ref) }) {
            _ = try await writer.write(newest.text, to: path, after: heads + [newest.ref], continuing: vault, at: newest.at)
        } else {
            _ = try await writer.delete(path, after: vault.heads(of: path), continuing: vault, at: now, nonce: Self.gonePrefix + UUID().uuidString)
        }
        vault = try await read()
        return others.isEmpty
    }

    /// Whether `one` is `other` or was written by somebody who had seen it.
    private static func isAfter(_ one: NoteRef, _ other: NoteRef, in vault: Vault) -> Bool {
        var looked: Set<NoteRef> = [], next = [one]
        while let ref = next.popLast() {
            if ref == other { return true }
            if looked.insert(ref).inserted { next += vault.notes[ref]?.parents ?? [] }
        }
        return false
    }

    /// What became of a `replace`.
    public enum Replaced: Sendable, Equatable {
        case written
        /// The folder no longer held what the caller had read, and holds this now (nil: nothing, or
        /// not even the folder the file goes in). Nothing was written.
        case changed(String?)
        case blocked(String)
    }

    /// Writes one file into a folder the vault has, as an editor saving it would, only while it
    /// still holds `expecting` (nil: only while nothing is there), so an edit that landed meanwhile
    /// is never written over. A sync carries it to the store. Like an editor's, it may land while a
    /// sync runs: each access is coordinated on its own, a sync holds none while it waits on the
    /// store, and it compares every file again before it changes it.
    public func replace(_ path: VaultPath, expecting: String?, with text: String) async throws -> Replaced {
        switch try await coordinatedReplace(url(of: path), expecting: expecting, with: text, making: false) {
        case .done: return .written
        case .gone: return .changed(nil)
        case .different(let current): return .changed(current)
        case .blocked(let why): return .blocked(why)
        }
    }

    /// The agents whose transcripts a Thing's folder holds, newest first.
    public func agents(of slug: String) async throws -> [ThingAgent] {
        guard let folder = ThingAgent.folder(of: slug) else { return [] }
        return try await coordinatedRead(url(of: folder)) { url in
            guard let descriptor = try self.openFolder(of: url.appendingPathComponent("any")) else { return [] }
            defer { close(descriptor) }
            let names = (try? FileManager.default.contentsOfDirectory(atPath: url.path(percentEncoded: false))) ?? []
            return names.compactMap { name -> ThingAgent? in
                var status = stat()
                guard let id = ThingAgent.id(ofAbout: name), case .text(let about) = self.reading(name, in: descriptor),
                      fstatat(descriptor, ThingAgent.transcript(id), &status, AT_SYMLINK_NOFOLLOW) == 0,
                      status.st_mode & S_IFMT == S_IFREG else { return nil }
                let changed = Date(timeIntervalSince1970: TimeInterval(status.st_mtimespec.tv_sec))
                return ThingAgent(id: id, slug: slug, about: about, changed: changed, bytes: Int(status.st_size))
            }
            .sorted { ($0.changed, $0.id) > ($1.changed, $1.id) }
        }
    }

    /// One agent's transcript as the folder has it; nil when it is not there or cannot be read.
    public func transcript(of agent: ThingAgent) async throws -> Data? {
        guard let folder = ThingAgent.folder(of: agent.slug), ThingAgent.isID(agent.id) else { return nil }
        let relative = "\(folder.string)/\(ThingAgent.transcript(agent.id))"
        return try await coordinatedRead(directory.appending(path: relative)) { _ in
            guard case .text(let text) = self.reading(relative) else { return nil }
            return Data(text.utf8)
        }
    }

    /// Keeps an agent's transcript in its Thing's folder, dated as the agent's own is, in place of
    /// an earlier copy; a newer one stands. False when the Thing has no folder, which is not made for it, or the file
    /// could not be written.
    public func keep(_ agent: ThingAgent, transcript: Data) async throws -> Bool {
        guard let folder = ThingAgent.folder(of: agent.slug), ThingAgent.isID(agent.id) else { return false }
        return try await Self.coordinated(url(of: folder), reading: false, options: 0, asking: asking) { url, cancellation in
            guard let thing = try self.openFolder(of: url) else { return false }
            close(thing)
            guard let descriptor = try self.openFolder(of: url.appendingPathComponent("any"), creating: true, check: cancellation.check) else { return false }
            defer { close(descriptor) }
            // A pass sweeps no hidden folder, so what a write cut off left here goes with the next one.
            for left in (try? FileManager.default.contentsOfDirectory(atPath: url.path(percentEncoded: false))) ?? [] where left.hasPrefix(Self.scratchPrefix) {
                _ = unlinkat(descriptor, left, 0)
            }
            let name = ThingAgent.transcript(agent.id)
            // Another device's, in a folder both have, may be newer and not have been listed.
            var there = stat()
            if fstatat(descriptor, name, &there, AT_SYMLINK_NOFOLLOW) == 0, there.st_mode & S_IFMT == S_IFREG,
               TimeInterval(there.st_mtimespec.tv_sec) > agent.changed.timeIntervalSince1970 { return true }
            guard try Self.place(transcript, as: name, in: descriptor, check: cancellation.check) else { return false }
            let time = timespec(tv_sec: Int(agent.changed.timeIntervalSince1970), tv_nsec: 0)
            _ = utimensat(descriptor, name, [time, time], AT_SYMLINK_NOFOLLOW)
            // Last, since it is what lists the agent.
            return try Self.place(Data(agent.about.utf8), as: ThingAgent.about(agent.id), in: descriptor, check: cancellation.check)
        }
    }

    /// The folder is shared with every other app that can reach a document
    /// folder, so nothing here reads or writes it uncoordinated: a read waits
    /// out a save in progress rather than seeing half of one, and a write is
    /// announced to whoever has the file open.
    private nonisolated func coordinatedRead<T: Sendable>(_ url: URL,
                                                          _ body: @escaping @Sendable (URL) throws -> T) async throws -> T {
        try await Self.coordinated(url, reading: true, options: 0, asking: asking) { url, _ in try body(url) }
    }

    /// What a write lands through before it is renamed into place. Hidden, so no editor
    /// shows it for the moment it exists, and prefixed, so a pass can tell one its own
    /// process left behind from anything else hidden in the folder.
    static let scratchPrefix = ".topo-writing-"

    /// Takes the whole folder away — the sign-out's own job, and the reason it is here and
    /// not on whoever is signing out: the folder is shared, so taking it away is a coordinated
    /// write like every other, an editor holding it makes that write wait as long as the
    /// editor likes, and a wait taken on the main thread is a phone the system kills. The wait
    /// is spent on this type's own queue, and the caller is suspended for it. A folder that is
    /// not there is not a failure; anything else the coordinator says is thrown, because a
    /// phone that signed out and still holds the memory has something to say.
    public static func removeFolder(at directory: URL) async throws {
        _ = try await coordinated(directory, reading: false,
                                  options: NSFileCoordinator.WritingOptions.forDeleting.rawValue) { url, cancellation -> Bool in
            try cancellation.check()
            do {
                try FileManager.default.removeItem(at: url)
            } catch let error as CocoaError where error.code == .fileNoSuchFile {
                return true
            }
            return true
        }
    }

    /// The queue every coordinated access is spent on, and the reason there is one:
    /// `NSFileCoordinator.coordinate` blocks its thread until every other accessor of the
    /// file has let go, and the threads a Swift task runs on are a handful the whole
    /// process shares. Blocking one from this actor is not this actor waiting — it is the
    /// harness, the log, and everything else in the process waiting, and on a machine with
    /// few cores a couple of such waits is all of them. The wait happens here instead, and
    /// the actor is suspended for as long as it lasts. Concurrent, because two accesses of
    /// different files have no reason to wait for each other.
    private static let coordinating = DispatchQueue(label: "zone.hexagon.topo.vault-coordination",
                                                    qos: .userInitiated, attributes: .concurrent)

    /// Cancellation as something the coordination thread can read. There is no task there
    /// to ask — `Task.isCancelled` off a task is always false — so the asking task's
    /// cancellation is carried in by hand, and a cancellation arriving while the access is
    /// parked is seen by the check next to the write when it is finally let through.
    final class Cancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled: Bool

        init(_ cancelled: Bool) { self.cancelled = cancelled }

        func cancel() { lock.withLock { cancelled = true } }

        func check() throws {
            if lock.withLock({ cancelled }) { throw CancellationError() }
        }
    }

    private nonisolated static func coordinated<T: Sendable>(
        _ url: URL, reading: Bool, options: UInt, asking: (@Sendable (URL, Bool) -> Void)? = nil,
        body: @escaping @Sendable (URL, Cancellation) throws -> T
    ) async throws -> T {
        let cancellation = Cancellation(Task.isCancelled)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, any Error>) in
                Self.coordinating.async {
                    asking?(url, reading)
                    continuation.resume(with: Result {
                        try Self.coordinate(url, reading: reading, options: options) { url in
                            try body(url, cancellation)
                        }
                    })
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    /// The coordinated access itself, on whatever thread it is handed.
    private nonisolated static func coordinate<T>(_ url: URL, reading: Bool, options: UInt,
                                                  body: (URL) throws -> T) throws -> T {
        var outcome: Result<T, any Error>?
        var failure: NSError?
        let coordinator = NSFileCoordinator()
        if reading {
            coordinator.coordinate(readingItemAt: url, options: NSFileCoordinator.ReadingOptions(rawValue: options),
                                   error: &failure) { url in
                outcome = Result { try body(url) }
            }
        } else {
            coordinator.coordinate(writingItemAt: url, options: NSFileCoordinator.WritingOptions(rawValue: options),
                                   error: &failure) { url in
                outcome = Result { try body(url) }
            }
        }
        if let failure { throw failure }
        guard let outcome else { throw CocoaError(.fileReadUnknown) }
        return try outcome.get()
    }

    private func read() async throws -> Vault {
        let vault = try await store.read()
        guard vault.isComplete else {
            throw MemoryError.incompleteVault(missing: vault.missing, unreadable: vault.unreadable)
        }
        return vault
    }

    private func noteWriter() async throws -> NoteWriter {
        if let writer { return writer }
        let made = try await store.writer(for: device)
        writer = made
        return made
    }

    private func url(of path: VaultPath) -> URL {
        path.components.reduce(directory) { $0.appendingPathComponent($1) }
    }

    /// Every readable file in the directory, by vault path. A file whose
    /// path a vault cannot hold, or whose bytes are not text, is reported
    /// as skipped and otherwise untouched.
    ///
    /// So is a symbolic link, and that one is not a nicety: a link inside
    /// the vault can point anywhere the app can read, and following one
    /// would copy a file the person never put in their memory into
    /// CloudKit. Only what is really in this folder is the vault's, which
    /// is checked twice — the link itself is refused, and every file's
    /// resolved path has to still be under the vault root.
    private func scan() async throws -> Scan {
        try await coordinatedRead(directory) { _ in try self.walkTree() }
    }

    /// What one look at the folder found: the text of every file it could read, the paths it
    /// found something at and could not read, and every name it left alone. The middle one is
    /// not a nicety — a path missing from `files` is how this mirror knows the person deleted
    /// a file, and bytes an editor saved as latin-1 are not a deletion.
    struct Scan: Sendable {
        var files: [VaultPath: String] = [:]
        var unreadable: Set<VaultPath> = []
        /// Those of the unreadable that are files and not text, each with its stamp.
        var others: [VaultPath: String] = [:]
        var skipped: [String] = []
        /// Why each skipped name was left alone, so a folder that will not sync says which
        /// file and which reason rather than only a count.
        var reasons: [String: String] = [:]
    }

    /// The whole vault, or what is under one folder of it; every path is the vault's own.
    private nonisolated func walkTree(under folder: VaultPath? = nil) throws -> Scan {
        var scan = Scan()
        let root = directory.standardizedFileURL.path
        guard let walk = FileManager.default.enumerator(at: folder.map { directory.appending(path: $0.string) } ?? directory,
                                                        includingPropertiesForKeys: [.isDirectoryKey],
                                                        options: []) else {
            return scan
        }
        for case let url as URL in walk {
            let full = url.standardizedFileURL.path
            guard full.hasPrefix(root + "/") else { continue }
            let relative = String(full.dropFirst(root.count + 1))
            let name = url.lastPathComponent
            if name.hasPrefix(".") {
                // A hidden name is somebody else's business — `.obsidian` is the vault's own
                // and never this mirror's, and this mirror's own `.topo` is nobody else's — so
                // the scan reads none of it, and takes none of it away either.
                if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                    walk.skipDescendants()
                }
                continue
            }
            // The walk says where to look; what is there is the open's to say. A name the
            // walk called a file can be a link or a folder by the time it is read, and a
            // link at any point of the way down is refused by the open rather than by a
            // look taken before it — so nothing outside the vault is ever read as being in
            // it, and a name this pass cannot read is left for the next one to look at.
            switch reading(relative) {
            case .missing:
                continue
            case .folder:
                continue
            case .blocked(let why):
                // Something is there; this pass cannot read it. Left alone, and — the point —
                // not read as an absence: a path the last sync wrote and this one cannot read
                // is not the person deleting their note from every device they own.
                scan.skipped.append(relative)
                scan.reasons[relative] = why
                if let path = VaultPath(relative) {
                    scan.unreadable.insert(path)
                    if why.hasPrefix(Self.notText) { scan.others[path] = stamp(relative) }
                }
            case .text(let text):
                guard let path = VaultPath(relative) else {
                    scan.skipped.append(relative)
                    scan.reasons[relative] = "is not a name a vault can hold"
                    continue
                }
                scan.files[path] = text
            }
        }
        scan.skipped.sort()
        return scan
    }

    private var stateURL: URL {
        directory.appendingPathComponent(".topo").appendingPathComponent("mirror.json")
    }

    /// The shape on disk. A state this cannot read is an empty one, which
    /// costs a conflict copy for anything edited since rather than an edit.
    private struct StoredState: Codable {
        var version: Int
        var files: [String: String]
        var heads: [String: [String]]
    }

    /// Coordinated like everything else in the folder: this file is the mirror's own, but it
    /// stands where every app that can open a document folder can reach it, and a read taken
    /// while somebody else is halfway through writing it is half a file.
    private func loadState() async throws -> State {
        let json = try await coordinatedRead(stateURL) { _ in self.reading(".topo/mirror.json") }
        guard case .text(let json) = json,
              let stored = try? JSONDecoder().decode(StoredState.self, from: Data(json.utf8)),
              stored.version == 1 else { return State() }
        var state = State()
        for (name, digest) in stored.files {
            if let path = VaultPath(name) { state.files[path] = digest }
        }
        for (name, refs) in stored.heads {
            if let path = VaultPath(name) { state.heads[path] = refs.compactMap(NoteRef.init(parsing:)) }
        }
        return state
    }

    private func save(_ state: State) async throws {
        var stored = StoredState(version: 1, files: [:], heads: [:])
        for (path, digest) in state.files { stored.files[path.string] = digest }
        for (path, heads) in state.heads { stored.heads[path.string] = heads.map(\.description) }
        let data = try JSONEncoder().encode(stored)
        // Coordinated, and through the folder's own descriptor: `.topo` is this mirror's own
        // file, but it stands in a folder every app on the phone can reach, so anybody holding
        // it is waited out and told of the replacement, and a name swapped for a link there
        // would otherwise put this state wherever it points.
        _ = try await Self.coordinated(stateURL, reading: false,
                                       options: NSFileCoordinator.WritingOptions.forReplacing.rawValue, asking: asking) { url, cancellation -> Bool in
            // Inside the coordination, like every other mutation: the wait for whoever holds
            // this file is as long as they like, and a baseline written after a sign-out says
            // this folder was shown things nobody will now put in it.
            guard let folder = try self.openFolder(of: url, creating: true, check: cancellation.check)
            else { throw CocoaError(.fileWriteUnknown) }
            defer { close(folder) }
            guard try Self.place(data, as: "mirror.json", in: folder, check: cancellation.check)
            else { throw CocoaError(.fileWriteUnknown) }
            return true
        }
    }

    private func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
