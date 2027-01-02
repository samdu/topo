import CryptoKit
import Foundation

/// Claude Code's own record of a conversation as it goes from one of the person's devices to another
/// (`docs/hub.md`, *The conversation's own file*): the session's transcript and the results Claude
/// Code put aside in files, with the person's keys and tokens out of both (`SessionPacker`), and which
/// turns of the log that conversation has been told.
public struct SessionMove: Sendable, Equatable {
    public struct File: Codable, Sendable, Equatable {
        public var name: String
        public var bytes: Int
        /// SHA-256, in hex.
        public var digest: String
    }

    /// What is said of it ahead of its bytes.
    public struct Head: Codable, Sendable, Equatable {
        public var session: String
        /// The folder of the session's own beside its transcript, as the mind it comes from is told
        /// it: the transcript names the files in it by this path.
        public var at: String
        /// Which turns of the log it has been told, by device.
        public var seen: [String: [ClosedRange<Int64>]]
        public var transcript: File
        public var results: [File]

        /// A head another device sent is taken only when every name in it is one this device may
        /// write and nothing in it is larger than what is ever moved.
        public var isSound: Bool {
            let names = results.map(\.name), files = [transcript] + results
            return SessionMove.isSession(session) && at.hasPrefix("/") && at.hasSuffix("/\(session)") && at.utf8.count < 1024
                && transcript.name == "\(session).jsonl" && transcript.bytes > 0 && transcript.bytes <= SessionMove.transcriptMost
                && names.allSatisfy(SessionMove.isResult) && Set(names.map { $0.lowercased() }).count == names.count && names.count <= SessionMove.resultsMost
                && files.allSatisfy { $0.bytes >= 0 && $0.digest.wholeMatch(of: /[0-9a-f]{64}/) != nil }
                && results.allSatisfy { $0.bytes <= SessionMove.resultMost }
                && files.reduce(0) { $0 + $1.bytes } <= SessionMove.most
                && seen.values.joined().allSatisfy { $0.lowerBound >= 0 && $0.upperBound < 1_000_000_000 }
                && seen.values.joined().reduce(0) { $0 + $1.count } <= 10_000_000
        }

        /// How many of `turns` the conversation has not been told.
        public func unseen(_ turns: some Sequence<TurnRef>) -> Int {
            turns.reduce(0) { count, turn in count + (seen[turn.device.rawValue]?.contains { $0.contains(turn.sequence) } == true ? 0 : 1) }
        }
    }

    public var head: Head
    public var transcript: Data
    /// In the order of the head's.
    public var results: [Data]

    /// The most ever moved: one larger stays where it is, and the next device is told the turns.
    public static let transcriptMost = 64 << 20
    public static let resultMost = 16 << 20
    public static let most = 128 << 20
    public static let resultsMost = 2000

    public init(session: String, at: String, seen: [String: [ClosedRange<Int64>]], transcript: Data, results: [(name: String, data: Data)]) {
        head = Head(session: session, at: at, seen: seen, transcript: Self.file("\(session).jsonl", transcript),
                    results: results.map { Self.file($0.name, $0.data) })
        self.transcript = transcript
        self.results = results.map(\.data)
    }

    /// Nil unless every byte is the one the head says.
    public init?(head: Head, transcript: Data, results: [Data]) {
        guard head.isSound, head.transcript == Self.file(head.transcript.name, transcript), results.count == head.results.count,
              zip(head.results, results).allSatisfy({ $0 == Self.file($0.name, $1) }) else { return nil }
        (self.head, self.transcript, self.results) = (head, transcript, results)
    }

    public static func digest(_ data: some DataProtocol) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func file(_ name: String, _ data: Data) -> File { File(name: name, bytes: data.count, digest: digest(data)) }

    /// The session's id goes into paths and arguments: it is a UUID, as Claude Code's are.
    static func isSession(_ id: String) -> Bool { id.wholeMatch(of: /[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}/) != nil }
    static func isResult(_ name: String) -> Bool { name.wholeMatch(of: /[A-Za-z0-9_-][A-Za-z0-9._-]{0,127}/) != nil }
}

/// What a device already has of a conversation's file, so only the rest is sent to it.
public struct SessionHeld: Codable, Sendable, Equatable {
    public var bytes: Int
    public var digest: String
    /// The results it has, whole, by their digests.
    public var results: Set<String>

    public init(bytes: Int = 0, digest: String = "", results: Set<String> = []) {
        (self.bytes, self.digest, self.results) = (bytes, digest, results)
    }

    /// Where in `move`'s transcript to go on from: 0 unless what is held is how it begins.
    public func start(in move: SessionMove) -> Int {
        guard bytes > 0, bytes <= move.transcript.count, SessionMove.digest(move.transcript.prefix(bytes)) == digest else { return 0 }
        return bytes
    }
}

/// Makes a conversation's file ready to leave the device: every key and token is taken out of it
/// (`TranscriptCleaner`), and out of each result Claude Code put in a file. It remembers what it
/// cleaned, so one sent after each reply costs that reply's lines and not the whole conversation.
public actor SessionPacker {
    private struct Kept {
        var session: String
        var secrets: [String]
        var raw: Int
        var digest: String
        var cleaner: TranscriptCleaner
        var cleaned: Data
        var results: [String: (raw: String, cleaned: Data?)] = [:]
    }

    private var kept: Kept?

    public init() {}

    public func forget() { kept = nil }

    /// Nil when there is nothing to move or it is larger than is ever moved. `secrets` is every value
    /// the device holds, read after `transcript` was, so one answered meanwhile is not in it unknown;
    /// without them nothing may be packed, which is the caller's to see to.
    public func pack(session: String, at: String, seen: [String: [ClosedRange<Int64>]], transcript: Data,
                     results: [(name: String, data: Data)], secrets: [String]) -> SessionMove? {
        // The last line may be half written.
        guard SessionMove.isSession(session), transcript.count <= SessionMove.transcriptMost,
              let end = transcript.lastIndex(of: UInt8(ascii: "\n")) else { return nil }
        let raw = transcript[transcript.startIndex...end]
        let hide = SecretHiding.hiding(secrets)
        let secrets = Set(secrets).sorted()
        var now: Kept
        if let kept, kept.session == session, kept.secrets == secrets, kept.raw <= raw.count,
           SessionMove.digest(raw.prefix(kept.raw)) == kept.digest {
            now = kept
        } else {
            now = Kept(session: session, secrets: secrets, raw: 0, digest: "", cleaner: TranscriptCleaner(hide: hide, learns: true, sparing: at), cleaned: Data())
        }
        kept = nil
        let known = now.cleaner.learned
        now.cleaned.append(now.cleaner.clean(Data(raw.dropFirst(now.raw))))
        if now.cleaner.learned != known {
            // A value an answer in it gave can stand in what came before that answer too.
            now.cleaner = TranscriptCleaner(hide: hide, learns: true, sparing: at, learned: now.cleaner.learned)
            now.cleaned = now.cleaner.clean(Data(raw))
            now.results = [:]
        }
        (now.raw, now.digest) = (raw.count, SessionMove.digest(raw))
        var files: [(name: String, data: Data)] = []
        for (name, data) in results where SessionMove.isResult(name) && data.count <= SessionMove.resultMost {
            if now.cleaner.holdsSecret(name) {
                files.append((name, Data(ThingAgent.leftOut.utf8)))
                continue
            }
            let digest = SessionMove.digest(data)
            if now.results[name]?.raw != digest {
                // One that is not text cannot be looked through, so it stays.
                now.results[name] = (digest, String(data: data, encoding: .utf8).map { Data(now.cleaner.hidden($0).utf8) })
            }
            if let cleaned = now.results[name]?.cleaned { files.append((name, cleaned)) }
        }
        kept = now
        let move = SessionMove(session: session, at: at, seen: seen, transcript: now.cleaned, results: files.sorted { $0.name < $1.name })
        return move.head.isSound ? move : nil
    }
}

/// The folder Claude Code keeps a mind's conversations in: `projects/<the working directory,
/// flattened>/<session>.jsonl`, and what it put aside in `<session>/tool-results`. That is its
/// layout as it is, and not one it documents.
///
/// The mind can write in there, so it is reached with no link followed below `root`.
public struct SessionFolder: Sendable {
    /// Claude Code's own folder on this device, as `within` under `root`, and the path the mind is
    /// told it is at.
    let root: URL
    let within: [String]
    let told: String
    let project: String
    private static let results = "tool-results"

    public enum Trouble: Error { case unreadable, unwritable }

    /// `told` is where the mind finds `root`, when that is not where it is (the phone's guest).
    public init(root: URL, within: [String] = [], told: String? = nil, workingDirectory: String) {
        (self.root, self.within) = (root, within)
        self.told = told ?? ([root.path(percentEncoded: false).trimmed] + within).joined(separator: "/")
        project = String(workingDirectory.trimmed.unicodeScalars.map { scalar in
            scalar.isASCII && (scalar.properties.isAlphabetic || scalar.properties.numericType != nil) ? Character(scalar) : "-"
        })
    }

    /// The session's own folder as the mind is told it.
    public func at(_ session: String) -> String { "\(told)/projects/\(project)/\(session)" }

    public func transcript(of session: String) -> Data? {
        guard SessionMove.isSession(session) else { return nil }
        return read("\(session).jsonl", in: [])
    }

    public func results(of session: String) -> [(name: String, data: Data)] {
        guard SessionMove.isSession(session), let folder = try? open([session, Self.results], making: false) else { return [] }
        defer { close(folder) }
        return names(in: folder).sorted().prefix(SessionMove.resultsMost).compactMap { name in
            read(name, in: [session, Self.results], most: SessionMove.resultMost).map { (name, $0) }
        }
    }

    /// Puts `move` where a resume on this device finds it, under an id of its own, which is returned:
    /// the id it came with can be a conversation's here too, the one it grew from. Nothing already
    /// here is written over, so until the id is recorded nothing has changed. The path and the id in
    /// it are named as they are here.
    public func place(_ move: SessionMove) throws -> String {
        guard move.head.isSound else { throw Trouble.unwritable }
        let session = UUID().uuidString.lowercased()
        do {
            for (file, data) in zip(move.head.results, move.results) { try write(data, named: file.name, in: [session, Self.results]) }
            let here = Self.renamed(move.transcript, from: move.head.at, to: at(session))
            try write(Self.replacing(Data(move.head.session.utf8), with: Data(session.utf8), in: here), named: "\(session).jsonl", in: [])
        } catch {
            remove(session)
            throw error
        }
        return session
    }

    /// Takes away a conversation that was placed here, once no record names it.
    public func remove(_ session: String) {
        guard SessionMove.isSession(session), let folder = try? open([], making: false) else { return }
        defer { close(folder) }
        unlinkat(folder, "\(session).jsonl", 0)
        if let results = try? open([session, Self.results], making: false) {
            for name in names(in: results) { unlinkat(results, name, 0) }
            close(results)
        }
        if let own = try? open([session], making: false) {
            unlinkat(own, Self.results, AT_REMOVEDIR)
            close(own)
        }
        // One with more in it than was placed stays.
        unlinkat(folder, session, AT_REMOVEDIR)
    }

    /// The names of the files in an open folder, which stays open.
    private func names(in folder: Int32) -> [String] {
        // The stream closes the descriptor it is given.
        let own = dup(folder)
        guard own >= 0, let stream = fdopendir(own) else { if own >= 0 { close(own) }; return [] }
        defer { closedir(stream) }
        var names: [String] = []
        while let entry = readdir(stream) {
            names.append(withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
            })
        }
        return names.filter(SessionMove.isResult)
    }

    /// The transcript with the path of the session's folder, where a string in it says it, changed.
    static func renamed(_ transcript: Data, from old: String, to new: String) -> Data {
        func written(_ path: String) -> Data {
            let text = (try? JSONSerialization.data(withJSONObject: [path], options: [.withoutEscapingSlashes])) ?? Data()
            return Data(text.dropFirst(2).dropLast(2))
        }
        return replacing(written(old + "/"), with: written(new + "/"), in: transcript)
    }

    private static func replacing(_ old: Data, with new: Data, in transcript: Data) -> Data {
        guard old != new, !old.isEmpty else { return transcript }
        var out = Data(), from = transcript.startIndex
        while let found = transcript.range(of: old, in: from..<transcript.endIndex) {
            out.append(transcript[from..<found.lowerBound])
            out.append(new)
            from = found.upperBound
        }
        out.append(transcript[from...])
        return out
    }

    private func read(_ name: String, in folders: [String], most: Int = SessionMove.transcriptMost) -> Data? {
        guard let folder = try? open(folders, making: false) else { return nil }
        defer { close(folder) }
        let file = openat(folder, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { return nil }
        defer { close(file) }
        var status = stat()
        guard fstat(file, &status) == 0, status.st_mode & S_IFMT == S_IFREG, status.st_size <= most else { return nil }
        return try? FileHandle(fileDescriptor: file, closeOnDealloc: false).readToEnd() ?? Data()
    }

    private func write(_ data: Data, named name: String, in folders: [String]) throws {
        let folder = try open(folders, making: true)
        defer { close(folder) }
        let part = ".\(UUID().uuidString).part"
        let file = openat(folder, part, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw Trouble.unwritable }
        do {
            let handle = FileHandle(fileDescriptor: file, closeOnDealloc: false)
            defer { close(file) }
            try handle.write(contentsOf: data)
        } catch {
            unlinkat(folder, part, 0)
            throw error
        }
        guard renameat(folder, part, folder, name) == 0 else {
            unlinkat(folder, part, 0)
            throw Trouble.unwritable
        }
    }

    /// `projects`, the working directory's folder in it, and then `folders`, one name at a time.
    private func open(_ folders: [String], making: Bool) throws -> Int32 {
        if making { try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
        var folder = Darwin.open(root.resolvingSymlinksInPath().path(percentEncoded: false), O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard folder >= 0 else { throw Trouble.unreadable }
        for name in within + ["projects", project] + folders {
            if making { mkdirat(folder, name, 0o700) }
            let next = openat(folder, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            close(folder)
            guard next >= 0 else { throw making ? Trouble.unwritable : Trouble.unreadable }
            folder = next
        }
        return folder
    }
}

private extension String {
    /// A folder's path with no slash at its end.
    var trimmed: String { count > 1 && hasSuffix("/") ? String(dropLast()) : self }
}

/// The one conversation another device sent, kept until this device takes the mind and goes on with
/// it. A newer one takes its place; it goes when it is taken up, and at a sign-out.
public struct SessionShelf: Sendable {
    let folder: URL
    /// How long a hub keeps one the phone has stopped sending: two weeks.
    public static let keptFor: TimeInterval = 14 * 86_400

    public init(folder: URL) { self.folder = folder }

    public func head() -> SessionMove.Head? {
        guard let data = try? Data(contentsOf: folder.appending(path: "head.json")),
              let head = try? JSONDecoder().decode(SessionMove.Head.self, from: data), head.isSound else { return nil }
        return head
    }

    /// Lets go of one that nobody has gone on with or sent anew for `age`.
    public func clear(olderThan age: TimeInterval, now: Date = Date()) {
        let file = folder.appending(path: "head.json").path(percentEncoded: false)
        guard let kept = (try? FileManager.default.attributesOfItem(atPath: file))?[.modificationDate] as? Date,
              now.timeIntervalSince(kept) > age else { return }
        clear()
    }

    /// What is here of the conversation `head` names.
    public func held(of head: SessionMove.Head) -> SessionHeld {
        guard let here = self.head(), here.session == head.session else { return SessionHeld() }
        return SessionHeld(bytes: here.transcript.bytes, digest: here.transcript.digest, results: Set(here.results.map(\.digest)))
    }

    /// Nil unless all of it is here as it was sent.
    public func load() -> SessionMove? {
        guard let head = head(), let transcript = try? Data(contentsOf: folder.appending(path: "transcript")) else { return nil }
        let results = head.results.compactMap { try? Data(contentsOf: folder.appending(path: "results/\($0.name)")) }
        return SessionMove(head: head, transcript: transcript, results: results)
    }

    public func keep(_ move: SessionMove) throws {
        let files = FileManager.default
        let next = folder.deletingLastPathComponent().appending(path: ".\(folder.lastPathComponent).next", directoryHint: .isDirectory)
        try? files.removeItem(at: next)
        do {
            try files.createDirectory(at: next.appending(path: "results"), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: next.path(percentEncoded: false))
            // Another device's copy is no part of this one's backup.
            var marked = next, values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? marked.setResourceValues(values)
            try move.transcript.write(to: next.appending(path: "transcript"))
            for (file, data) in zip(move.head.results, move.results) { try data.write(to: next.appending(path: "results/\(file.name)")) }
            try JSONEncoder().encode(move.head).write(to: next.appending(path: "head.json"))
            clear()
            try files.moveItem(at: next, to: folder)
        } catch {
            try? files.removeItem(at: next)
            throw error
        }
    }

    /// Keeps the conversation `head` names, from what is here of it already and what was sent of the
    /// rest: the transcript from `start` on, and the results `held(of:)` did not name, in the head's
    /// order. False, with what was here left as it was, unless it all comes to what the head says.
    public func keep(_ head: SessionMove.Head, from start: Int, rest: Data, results sent: [Data]) -> Bool {
        let held = held(of: head), before = start > 0 || !held.results.isEmpty ? load() : nil
        guard start == 0 || (start == held.bytes && before != nil) else { return false }
        var known = Dictionary(zip(before?.head.results.map(\.digest) ?? [], before?.results ?? [])) { one, _ in one }
        var sent = sent[...]
        var results: [Data] = []
        for file in head.results {
            if !held.results.contains(file.digest) {
                guard let next = sent.popFirst() else { return false }
                known[file.digest] = next
            }
            guard let data = known[file.digest] else { return false }
            results.append(data)
        }
        guard sent.isEmpty, let move = SessionMove(head: head, transcript: (before?.transcript.prefix(start) ?? Data()) + rest, results: results) else { return false }
        return (try? keep(move)) != nil
    }

    public func clear() { try? FileManager.default.removeItem(at: folder) }
}
