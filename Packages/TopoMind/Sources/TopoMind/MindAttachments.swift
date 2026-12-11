import Foundation
import TopoCore

/// A file a turn answered on this Mac names (`AttachmentLine`), brought from the record the phone
/// saved beside the turn (`TurnAttachment`) into the mind's home, at `shared/<nonce>/<name>` under
/// its working directory, and the words the mind is given made to name that path. The log's own
/// text is never changed: only the input this Mac's mind reads.
public enum MindAttachments {
    /// What became of one turn's file on this Mac.
    public enum Outcome: Equatable, Sendable {
        /// In the mind's home, at this path.
        case placed(String)
        /// No file under the turn's nonce: the phone sent none, or it has not reached iCloud.
        case notSent
        /// iCloud did not answer when this Mac asked.
        case unreachable
        /// Fetched, and could not be written into the mind's home.
        case unwritable
    }

    /// Where a file is written into the home: a write blocks, so it is kept off the cooperative pool.
    private static let writing = DispatchQueue(label: "zone.hexagon.topo.mind-attachments", qos: .userInitiated)

    /// The home's folder shared files are kept under, as the phone's guest keeps them.
    public static let folder = "shared"

    /// Fetches `line`'s file with `fetch` and places it under `work`.
    public static func bring(_ line: AttachmentLine, under work: URL,
                             fetch: @Sendable (AttachmentLine) async throws -> TurnAttachment.Fetched) async -> Outcome {
        // Placed by an earlier pass, whose reply may have let the record go: the home's copy is the file.
        if let path = existing(line, under: work) { return .placed(path) }
        let fetched: TurnAttachment.Fetched
        do {
            fetched = try await fetch(line)
        } catch {
            return .unreachable
        }
        guard case .file(let data) = fetched else { return .notSent }
        // A pass stopped while the file came writes nothing into the home.
        guard !Task.isCancelled else { return .unreachable }
        // Up to 20 MB written and synced: on a queue of its own, not the cooperative pool.
        let placed = await withCheckedContinuation { (answer: CheckedContinuation<String?, Never>) in
            writing.async { answer.resume(returning: place(data, nonce: line.nonce, name: line.name, under: work)) }
        }
        return placed.map(Outcome.placed) ?? .unwritable
    }

    /// The words `text` holds with `line` made to say what became of its file here: the path in
    /// this Mac's home where it was placed, or a line under it saying why it is not here.
    public static func words(_ text: String, line: AttachmentLine, outcome: Outcome) -> String {
        let said = String(text[line.range])
        let replaced: String
        switch outcome {
        case .placed(let path):
            replaced = said.replacingOccurrences(of: line.path, with: path)
        case .notSent:
            replaced = said + "\n[It is not on this Mac: no copy of it came with the turn. Ask them to send it again, or to answer this turn on the phone.]"
        case .unreachable:
            replaced = said + "\n[It is not on this Mac: iCloud did not answer when this Mac asked for it.]"
        case .unwritable:
            replaced = said + "\n[It is not on this Mac: it came, and could not be written into this Mac's home.]"
        }
        return text.replacingCharacters(in: line.range, with: replaced)
    }

    /// Writes `data` at `shared/<nonce>/<name>` under `work`, walking by descriptor with no link
    /// followed: the mind runs as this user and can make links in its home. Written under a hidden
    /// name and renamed into place only where nothing stands at the name, so the mind never reads
    /// half a file and nothing of its own is written over. A file already there with the same bytes
    /// is an earlier pass's, and is the answer; one with other bytes is not. The path, or nil.
    public static func place(_ data: Data, nonce: String, name: String, under work: URL) -> String? {
        guard AttachmentLine.isNonce(Substring(nonce)), AttachmentLine.isPlain(Substring(name)) else { return nil }
        try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        var directory = open(work.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard directory >= 0 else { return nil }
        defer { close(directory) }
        for part in [folder, nonce] {
            if mkdirat(directory, part, 0o700) != 0, errno != EEXIST { return nil }
            let next = openat(directory, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else { return nil }
            close(directory)
            directory = next
        }
        let path = work.appending(path: folder).appending(path: nonce).appending(path: name).path
        if let existing = read(name, in: directory) { return existing == data ? path : nil }
        let partial = ".\(name).\(UUID().uuidString.lowercased()).partial"
        let file = openat(directory, partial, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
        } catch {
            unlinkat(directory, partial, 0)
            return nil
        }
        guard renameatx_np(directory, partial, directory, name, UInt32(RENAME_EXCL)) == 0 else {
            unlinkat(directory, partial, 0)
            // A file that arrived at the name meanwhile is taken only if it is this one.
            return read(name, in: directory) == data ? path : nil
        }
        return path
    }

    /// The path of `line`'s file in the mind's home when a regular file stands there, reached with
    /// no link followed; nil otherwise.
    static func existing(_ line: AttachmentLine, under work: URL) -> String? {
        guard AttachmentLine.isNonce(Substring(line.nonce)), AttachmentLine.isPlain(Substring(line.name)) else { return nil }
        let base = open(work.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard base >= 0 else { return nil }
        defer { close(base) }
        var status = stat()
        guard fstatat(base, [folder, line.nonce, line.name].joined(separator: "/"), &status, AT_SYMLINK_NOFOLLOW_ANY) == 0,
              status.st_mode & S_IFMT == S_IFREG else { return nil }
        return work.appending(path: folder).appending(path: line.nonce).appending(path: line.name).path
    }

    /// The bytes of the regular file `name` in `directory`, with no link followed and no more read
    /// than a turn's file may be; nil otherwise.
    private static func read(_ name: String, in directory: Int32) -> Data? {
        let file = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        var status = stat()
        guard fstat(file, &status) == 0, status.st_mode & S_IFMT == S_IFREG, status.st_size <= TurnAttachment.limit else { return nil }
        guard let data = try? handle.read(upToCount: TurnAttachment.limit + 1) else { return nil }
        return data
    }
}
