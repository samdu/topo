import Foundation
import TopoCore

/// A file a turn answered on this Mac names (`AttachmentLine`), brought from the record the phone
/// saved beside the turn (`TurnAttachment`) into the mind's home, at `shared/<nonce>/<name>` under
/// its working directory, and the words the mind is given made to name that path. The log's own
/// text is never changed: only the input this Mac's mind reads.
public enum MindAttachments {
    /// What became of one turn's file on this Mac.
    public enum Outcome: Equatable, Sendable {
        /// In the mind's home, at this path, as this copy.
        case placed(String, Copy)
        /// No file under the turn's nonce: the phone sent none, or it has not reached iCloud.
        case notSent
        /// iCloud did not answer when this Mac asked.
        case unreachable
        /// Fetched, and could not be written into the mind's home.
        case unwritable
        /// Placed here once and its record let go, and the copy is gone from the home or changed.
        case gone
    }

    /// The file this Mac placed, as the file system knows it: a file standing at its path is
    /// that copy only while all three are the same (`kept`), and the home is the mind's to change.
    public struct Copy: Codable, Equatable, Sendable {
        public var inode: UInt64
        public var size: Int64
        /// Its modification time, in nanoseconds since 1970: any write moves it.
        public var modified: Int64

        init(_ status: stat) {
            inode = UInt64(status.st_ino)
            size = Int64(status.st_size)
            modified = Int64(status.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(status.st_mtimespec.tv_nsec)
        }
    }

    /// Where a file is written into the home: a write blocks, so it is kept off the cooperative
    /// pool, and a pass stopped while the write waited or ran places nothing (`place`).
    private static let writing = Confined((), label: "zone.hexagon.topo.mind-attachments")

    /// The points of `place` a suite acts at.
    public enum PlaceStep: Sendable { case written, renamed }

    /// The home's folder shared files are kept under, as the phone's guest keeps them.
    public static let folder = "shared"

    /// Fetches `line`'s file with `fetch` and places it under `work`. A file with other bytes
    /// already at the name is not taken for it.
    public static func bring(_ line: AttachmentLine, under work: URL,
                             fetch: @Sendable (AttachmentLine) async throws -> TurnAttachment.Fetched) async -> Outcome {
        let fetched: TurnAttachment.Fetched
        do {
            fetched = try await fetch(line)
        } catch {
            return .unreachable
        }
        guard case .file(let data) = fetched else { return .notSent }
        // Up to 20 MB written and synced: on a queue of its own, not the cooperative pool.
        let placed: (String, Copy)?
        do {
            placed = try await writing.run { _, cancellation in
                try place(data, nonce: line.nonce, name: line.name, under: work, cancellation: cancellation)
            }
        } catch {
            // Stopped: nothing was placed.
            return .unreachable
        }
        return placed.map { Outcome.placed($0.0, $0.1) } ?? .unwritable
    }

    /// The words `text` holds with `line` made to say what became of its file here: the path in
    /// this Mac's home where it was placed, or a line under it saying why it is not here.
    public static func words(_ text: String, line: AttachmentLine, outcome: Outcome) -> String {
        let said = String(text[line.range])
        let replaced: String
        switch outcome {
        case .placed(let path, _):
            replaced = said.replacingOccurrences(of: line.path, with: path)
        case .notSent:
            replaced = said + "\n[It is not on this Mac: no copy of it came with the turn. Ask them to send it again, or to answer this turn on the phone.]"
        case .unreachable:
            replaced = said + "\n[It is not on this Mac: iCloud did not answer when this Mac asked for it.]"
        case .unwritable:
            replaced = said + "\n[It is not on this Mac: it came, and could not be written into this Mac's home.]"
        case .gone:
            replaced = said + "\n[It is not on this Mac any more: the copy this Mac kept of it is gone from its home or was changed.]"
        }
        return text.replacingCharacters(in: line.range, with: replaced)
    }

    /// Writes `data` at `<folder>/<nonce>/<name>` under `work` (`shared` unless told), walking by descriptor with no link
    /// followed: the mind runs as this user and can make links in its home. Written under a hidden
    /// name and renamed into place only where nothing stands at the name, so the mind never reads
    /// half a file and nothing of its own is written over. A file already there with the same bytes
    /// is an earlier pass's, and is the answer; one with other bytes is not. `cancellation` is
    /// judged right before the rename, so a call cancelled while it waited (`Confined.run`) or
    /// wrote leaves no file under the name. `step` is told each point a suite acts at: the
    /// file written, and renamed into place. The copy is the one written, and a file at the name after the rename that is not it is
    /// refused. The path and the copy, or nil.
    public static func place(_ data: Data, nonce: String, name: String, under work: URL, in top: String = folder,
                             cancellation: Cancellation = Cancellation(),
                             step: (PlaceStep) -> Void = { _ in }) throws -> (String, Copy)? {
        guard AttachmentLine.isNonce(Substring(nonce)), AttachmentLine.isPlain(Substring(name)),
              AttachmentLine.isPlain(Substring(top)) else { return nil }
        try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        var directory = open(work.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard directory >= 0 else { return nil }
        defer { close(directory) }
        for part in [top, nonce] {
            if mkdirat(directory, part, 0o700) != 0, errno != EEXIST { return nil }
            let next = openat(directory, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else { return nil }
            close(directory)
            directory = next
        }
        let path = work.appending(path: top).appending(path: nonce).appending(path: name).path
        if let existing = read(name, in: directory) { return existing.data == data ? (path, existing.copy) : nil }
        let partial = ".\(name).\(UUID().uuidString.lowercased()).partial"
        let file = openat(directory, partial, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        // The copy is the file this call wrote, as its own descriptor knows it: what stands at the
        // name after the rename is taken only if it is still that file.
        var status = stat()
        do {
            try handle.write(contentsOf: data)
            try handle.synchronize()
            guard fstat(file, &status) == 0 else { throw CocoaError(.fileWriteUnknown) }
            try handle.close()
        } catch {
            unlinkat(directory, partial, 0)
            return nil
        }
        let copy = Copy(status)
        step(.written)
        do {
            try cancellation.check()
        } catch {
            unlinkat(directory, partial, 0)
            throw error
        }
        guard renameatx_np(directory, partial, directory, name, UInt32(RENAME_EXCL)) == 0 else {
            unlinkat(directory, partial, 0)
            // A file that arrived at the name meanwhile is taken only if it is this one.
            guard let there = read(name, in: directory), there.data == data else { return nil }
            return (path, there.copy)
        }
        step(.renamed)
        var standing = stat()
        guard fstatat(directory, name, &standing, AT_SYMLINK_NOFOLLOW) == 0, standing.st_mode & S_IFMT == S_IFREG,
              Copy(standing) == copy else { return nil }
        return (path, copy)
    }

    /// The path of `line`'s file in the mind's home while the file standing there, reached with no
    /// link followed, is still `copy`; nil otherwise.
    public static func kept(_ line: AttachmentLine, as copy: Copy, under work: URL) -> String? {
        guard AttachmentLine.isNonce(Substring(line.nonce)), AttachmentLine.isPlain(Substring(line.name)) else { return nil }
        let base = open(work.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard base >= 0 else { return nil }
        defer { close(base) }
        var status = stat()
        guard fstatat(base, [folder, line.nonce, line.name].joined(separator: "/"), &status, AT_SYMLINK_NOFOLLOW_ANY) == 0,
              status.st_mode & S_IFMT == S_IFREG, Copy(status) == copy else { return nil }
        return work.appending(path: folder).appending(path: line.nonce).appending(path: line.name).path
    }

    /// The bytes of the regular file `name` in `directory`, with no link followed and no more read
    /// than a turn's file may be, and the copy they are; nil otherwise.
    private static func read(_ name: String, in directory: Int32) -> (data: Data, copy: Copy)? {
        let file = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        var status = stat()
        guard fstat(file, &status) == 0, status.st_mode & S_IFMT == S_IFREG, status.st_size <= TurnAttachment.limit else { return nil }
        guard let data = try? handle.read(upToCount: TurnAttachment.limit + 1) else { return nil }
        return (data, Copy(status))
    }
}
