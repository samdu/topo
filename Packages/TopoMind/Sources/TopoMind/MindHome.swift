import Foundation
import TopoCore

/// The mind's home on a Mac: a working directory and a Claude Code config directory of its own
/// under `~/Library/Application Support/Topo Hub`, so nothing of the Mac user's own Claude Code
/// (`~/.claude`, its login, settings, memory and sessions) reaches it.
///
/// Claude Code reads a `CLAUDE.md`, a `CLAUDE.local.md` and a `.claude/CLAUDE.md` from the working
/// directory and from every directory above it, so a home under the user's home folder would read
/// `~/.claude/CLAUDE.md` as a project's memory. The config directory's `settings.json` therefore
/// carries a `claudeMdExcludes` entry for each of those in every directory above the working
/// directory; the working directory's own are the mind's and are left read. The same file has the
/// hook that tells each session what the mind's words between messages are for (`unaskedNote`).
public enum MindHome {
    /// `~/Library/Application Support/Topo Hub`.
    public static var root: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/Topo Hub", directoryHint: .isDirectory)
    }

    /// The root a hub on the in-memory store keeps beside the real one, or the real one.
    public static func root(memory: Bool) -> URL {
        memory ? root.deletingLastPathComponent().appending(path: "Topo Hub (memory store)", directoryHint: .isDirectory) : root
    }

    /// Where the hub puts the mind's own commands (`topo`), first on its path.
    public static var bin: URL { root.appending(path: "bin", directoryHint: .isDirectory) }
    public static var work: URL { root.appending(path: "home", directoryHint: .isDirectory) }
    public static var config: URL { root.appending(path: "claude", directoryHint: .isDirectory) }

    /// What the Bash tool finds commands on: the hub's own (`bin`), Homebrew's two prefixes, the user's own `~/.local/bin`
    /// (where Claude Code's installer puts `claude`), then the system's.
    public static var path: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [bin.path, "/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin", "\(home)/.local/bin",
                "/usr/bin", "/bin", "/usr/sbin", "/sbin"].joined(separator: ":")
    }

    /// The brain's configuration in this home.
    public static func configuration(work: URL = MindHome.work, config: URL = MindHome.config,
                                     claude: URL = NativeBrain.Configuration.defaultClaude) -> NativeBrain.Configuration {
        var configuration = NativeBrain.Configuration(workingDirectory: work, configDirectory: config, claude: claude,
                                                      permissionMode: "auto", environment: ["PATH": path])
        let launch = config.deletingLastPathComponent().appending(path: MindLaunch.fileName)
        configuration.extraArguments = { MindLaunch.arguments(at: launch) }
        return configuration
    }

    public struct Unreadable: Error, CustomStringConvertible {
        public let description: String
    }

    /// What each session is told as it starts, resumes, is compacted or cleared. A hook tells it and
    /// not `--append-system-prompt`, which Claude Code keeps from a conversation's first request and
    /// so says nothing to one already begun (2.1.358, `--system-prompt-snapshot`).
    static let unaskedNote = "When work you left in the background reports back between the person's messages, "
        + "what you say then is put in the chat as a message from you. Say only what they would want to know, briefly, "
        + "or answer with exactly \(Inbox.nothing) and they see nothing."
    /// In the hook's command, so that a later hub finds its own among the person's.
    private static let hookMark = ": topo-unasked;"

    /// `hooks` with the note's hook in it once, as this hub words it, and every other as it was. Nil
    /// for one that is not the shape Claude Code reads, which is the person's to put right.
    static func hooks(_ hooks: Any?) -> [String: Any]? {
        guard var hooks = (hooks ?? [String: Any]()) as? [String: Any],
              let starts = (hooks["SessionStart"] ?? [[String: Any]]()) as? [[String: Any]] else { return nil }
        let quoted = unaskedNote.replacingOccurrences(of: "'", with: #"'\''"#)
        let own: [String: Any] = ["hooks": [["type": "command", "command": "\(hookMark) echo '\(quoted)'"]]]
        // A group can hold the person's commands beside the hub's: only the hub's own is taken out.
        hooks["SessionStart"] = starts.compactMap { start -> [String: Any]? in
            guard let commands = start["hooks"] as? [[String: Any]] else { return start }
            let theirs = commands.filter { ($0["command"] as? String)?.hasPrefix(hookMark) != true }
            guard theirs.count < commands.count else { return start }
            guard !theirs.isEmpty else { return nil }
            var start = start
            start["hooks"] = theirs
            return start
        } + [own]
        return hooks
    }

    /// Makes both directories and puts the excludes and the hook into the config directory's `settings.json`,
    /// keeping everything else the file holds. A file that is not a JSON object is left as it is
    /// and is an error: it is the person's, and nothing here writes over it.
    public static func prepare(work: URL = MindHome.work, config: URL = MindHome.config) throws {
        let files = FileManager.default
        try files.createDirectory(at: work, withIntermediateDirectories: true)
        try files.createDirectory(at: config, withIntermediateDirectories: true)
        let wanted = excludes(above: work)
        try settings(in: config) { object in
            let kept = object["claudeMdExcludes"] as? [String] ?? []
            object["claudeMdExcludes"] = kept + wanted.filter { !kept.contains($0) }
            if let told = hooks(object["hooks"]) { object["hooks"] = told }
        }
    }

    /// Lets the mind work in `folder` and in no other under `drive`, by its settings'
    /// `additionalDirectories`: Claude Code judges a write by where a link leads, and denies one that
    /// leads out of its directories. A running one reads the file within a second or so of its being
    /// written (2.1.358), but not one written in the moment it starts: so this writes it every time,
    /// changed or not, and what a start missed is read at the next look.
    static func allow(_ folder: String?, under drive: String, config: URL) throws {
        try settings(in: config, always: true) { object in
            var permissions = object["permissions"] as? [String: Any] ?? [:]
            let listed = permissions["additionalDirectories"] as? [String] ?? []
            let wanted = listed.filter { !$0.hasPrefix(drive + "/") } + (folder.map { [$0] } ?? [])
            guard wanted != listed else { return }
            permissions["additionalDirectories"] = wanted
            object["permissions"] = permissions
        }
    }

    private static let writing = NSLock()

    /// Changes the config directory's `settings.json`, and unless `always` writes it only when that
    /// changed something. One that is not there is not made for nothing.
    private static func settings(in config: URL, always: Bool = false, _ change: (inout [String: Any]) -> Void) throws {
        try writing.withLock {
            let settings = config.appending(path: "settings.json")
            var object: [String: Any] = [:]
            if FileManager.default.fileExists(atPath: settings.path) {
                let data = try Data(contentsOf: settings)
                guard let read = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw Unreadable(description: "\(settings.path) is not a JSON object")
                }
                object = read
            }
            let before = object as NSDictionary
            change(&object)
            guard !before.isEqual(to: object) || always && !object.isEmpty else { return }
            try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
            let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            try data.write(to: settings, options: .atomic)
        }
    }

    /// The memory files Claude Code would read in every directory above `work`, by absolute path.
    static func excludes(above work: URL) -> [String] {
        var out: [String] = []
        var directory = work.standardizedFileURL.deletingLastPathComponent()
        while true {
            let base = directory.path == "/" ? "" : directory.path
            out += ["\(base)/CLAUDE.md", "\(base)/CLAUDE.local.md", "\(base)/.claude/CLAUDE.md"]
            if directory.path == "/" { break }
            directory = directory.deletingLastPathComponent()
        }
        return out
    }
}
