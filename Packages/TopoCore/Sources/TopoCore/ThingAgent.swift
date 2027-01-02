import Foundation

/// An agent that worked on a Thing, by the two files Claude Code keeps of it: its transcript and
/// what it says about it. Both are kept in the Thing's folder as Claude Code named them, so they
/// can be put back for the agent to be gone on with (`ThingAgents`).
///
/// Which Thing it worked on is in the description it was started with, `things/<slug>: <what for>`,
/// which the `things` skill has the mind write.
public struct ThingAgent: Identifiable, Equatable, Sendable {
    public let id: String
    public let slug: String
    /// Claude Code's own JSON about it.
    public let about: String
    /// When its transcript last changed, to the second.
    public let changed: Date
    public let bytes: Int
    /// What it was started for.
    public let purpose: String
    /// It is a fork of the conversation, which it remembers only beside that conversation's own
    /// transcript.
    public let isFork: Bool

    /// Nil when `about` does not say it is an agent of a Thing, or of another than `slug`.
    public init?(id: String, slug: String? = nil, about: String, changed: Date, bytes: Int) {
        guard Self.isID(id), let read = (try? JSONSerialization.jsonObject(with: Data(about.utf8))) as? [String: Any],
              let description = read["description"] as? String,
              let match = description.wholeMatch(of: /\s*things\/([a-z0-9-]{1,40})\s*:\s*(.*)/.dotMatchesNewlines()),
              slug == nil || slug == String(match.1) else { return nil }
        (self.id, self.slug, self.about, self.bytes) = (id, String(match.1), about, bytes)
        self.changed = Date(timeIntervalSince1970: changed.timeIntervalSince1970.rounded(.down))
        purpose = match.2.trimmingCharacters(in: .whitespacesAndNewlines)
        isFork = read["isFork"] as? Bool ?? false
    }

    /// The id goes into file names and to the mind, so it is letters, digits and hyphens.
    public static func isID(_ id: String) -> Bool { id.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9-]{0,63}/) != nil }

    public static func transcript(_ id: String) -> String { "agent-\(id).jsonl" }
    public static func about(_ id: String) -> String { "agent-\(id).meta.json" }

    /// Where what is said of an agent waits while its transcript is put in place. It is the one to go by once
    /// the transcript there has its date, and no version's until then (`VaultMirror.keep`).
    static func waiting(_ id: String) -> String { VaultMirror.scratchPrefix + about(id) }

    /// The id in the name of one that waits.
    static func id(ofWaiting name: String) -> String? {
        name.hasPrefix(VaultMirror.scratchPrefix) ? id(ofAbout: String(name.dropFirst(VaultMirror.scratchPrefix.count))) : nil
    }

    /// The path of the transcript beside a file that says what an agent is; nil for any other file.
    static func transcript(besideAbout path: String) -> String? {
        path.hasSuffix(".meta.json") ? path.dropLast(".meta.json".count) + ".jsonl" : nil
    }

    /// The path of the file that says what an agent is, beside its transcript; nil for any other file.
    static func about(besideTranscript path: String) -> String? {
        isKept(path) && path.hasSuffix(".jsonl") ? path.dropLast(".jsonl".count) + ".meta.json" : nil
    }

    /// The id in the name of a file that says what an agent is.
    public static func id(ofAbout name: String) -> String? {
        guard let match = name.wholeMatch(of: /agent-(.+)\.meta\.json/), isID(String(match.1)) else { return nil }
        return String(match.1)
    }

    /// The commands whose answer is a secret by what they are.
    private static let answersSecret = #"\btopo\s+(secret|github\s+(token|credential))\b"#
    /// Those of them that answer with the secret itself.
    private static let answersValue = #"\btopo\s+(secret\s+get|github\s+(token|credential))\b"#
    /// A file Claude Code puts a result in, one too long or of a command in the background: the
    /// last name on its path, without its ending.
    private static let resultFile = #"(?<=/tasks/|/tool-results/)[A-Za-z0-9_-]{6,}"#
    /// Where a command puts what it prints: after `>`, `>>`, `tee` or `-o`.
    private static let writes = #"(?:>>?|\btee(?:\s+-a)?\s|\s(?:-o|--out-file|--output)[\s=])\s*["']?(?!/dev/)([^\s"'|;&<>()]+)"#

    /// A transcript as it may be kept where the person's files are: `hide` over every string in
    /// it, and what a command that answers a secret answered left out, with what was answered later
    /// by a call that names a file the answer was put in, by the command or by Claude Code. It works line by line on what the JSON holds
    /// and not on its text, so what is kept is JSON still; a line that is not, the last of an
    /// agent cut off, is left out. What the app answered itself
    /// `hide` knows, wherever it went; the calls are followed as well for one it has let go.
    /// The same lines give the same bytes, whenever they are cleaned.
    public static func withoutSecrets(_ transcript: Data, hide: @escaping (String) -> String) -> Data {
        var cleaner = TranscriptCleaner(hide: hide)
        return cleaner.clean(transcript)
    }

    /// The agent with `hide` over what is said about it; nil when that no longer names its Thing.
    public func withoutSecrets(hide: @escaping (String) -> String) -> ThingAgent? {
        guard let read = (try? JSONSerialization.jsonObject(with: Data(about.utf8))) as? [String: Any] else { return nil }
        var cleaning = Cleaning(hide: hide)
        guard let data = try? JSONSerialization.data(withJSONObject: cleaning.entry(read), options: [.withoutEscapingSlashes, .sortedKeys]) else { return nil }
        return ThingAgent(id: id, slug: slug, about: String(decoding: data, as: UTF8.self), changed: changed, bytes: bytes)
    }

    public static let leftOut = "[left out: a secret]"

    fileprivate struct Cleaning {
        var hide: (String) -> String
        /// Takes what an answer that is left out said; nil where nothing is learned from one.
        var learn: ((Any) -> Void)?
        /// The calls whose answers are left out, by id, and the files those answers are in.
        var calls: Set<String> = []
        /// Those of them whose answer is a value, and not a list of what there is.
        var values: Set<String> = []
        var files: Set<String> = []

        mutating func entry(_ entry: [String: Any]) -> [String: Any] {
            var entry = entry
            // Claude Code keeps a result a second time beside the message.
            if let second = entry["toolUseResult"], results(in: entry).contains(where: calls.contains) {
                note(filesIn: second)
                if results(in: entry).contains(where: values.contains) { learn?(second) }
                entry["toolUseResult"] = ThingAgent.leftOut
            }
            return cleaned(entry, at: .entry) as? [String: Any] ?? [:]
        }

        private func results(in entry: [String: Any]) -> [String] {
            ((entry["message"] as? [String: Any])?["content"] as? [Any] ?? []).compactMap { ($0 as? [String: Any])?["tool_use_id"] as? String }
        }

        /// Where Claude Code's own words are, and not what anyone said: what it goes on with an agent by.
        private enum Place {
            case entry, message, block, other
            var own: Set<String> {
                switch self {
                // What is said about an agent is one too, and names the model it goes on with.
                case .entry: ["type", "uuid", "parentUuid", "sessionId", "agentId", "timestamp", "version", "requestId", "model"]
                case .message: ["id", "type", "role", "model"]
                case .block: ["id", "type", "tool_use_id", "name"]
                case .other: []
                }
            }
            func inside(_ key: String) -> Place {
                switch (self, key) {
                case (.entry, "message"): .message
                case (.message, "content"): .block
                default: .other
                }
            }
        }

        private mutating func cleaned(_ value: Any, at place: Place = .other) -> Any {
            if let text = value as? String { return hide(text) }
            if let list = value as? [Any] { return list.map { cleaned($0, at: place) } }
            guard var object = value as? [String: Any] else { return value }
            if object["type"] as? String == "tool_use", let id = object["id"] as? String, let input = object["input"] {
                let said = Self.strings(in: input)
                let named = said.contains { text in files.contains { names($0, in: text) } }
                if named || said.contains(where: { $0.range(of: ThingAgent.answersSecret, options: .regularExpression) != nil }) {
                    calls.insert(id)
                    if named || said.contains(where: { $0.range(of: ThingAgent.answersValue, options: .regularExpression) != nil }) { values.insert(id) }
                    for text in said { note(writtenBy: text) }
                }
            }
            if let id = object["tool_use_id"] as? String, calls.contains(id), let content = object["content"] {
                note(filesIn: content)
                if values.contains(id) { learn?(content) }
                object["content"] = ThingAgent.leftOut
            }
            var clean: [String: Any] = [:]
            // The model's own signature is checked when it is sent back, and holds no words.
            for (key, value) in object { clean[key] = key == "signature" || (place.own.contains(key) && value is String) ? value : cleaned(value, at: place.inside(key)) }
            return clean
        }

        private mutating func note(filesIn value: Any) {
            for text in Self.strings(in: value) {
                var from = text.startIndex
                while let found = text.range(of: ThingAgent.resultFile, options: .regularExpression, range: from..<text.endIndex) {
                    // And the folder it is in, for one read by a pattern from there.
                    files.formUnion([String(text[found]), "tool-results", "/tasks"])
                    from = found.upperBound
                }
            }
        }

        private mutating func note(writtenBy command: String) {
            guard let pattern = try? NSRegularExpression(pattern: ThingAgent.writes) else { return }
            for match in pattern.matches(in: command, range: NSRange(command.startIndex..., in: command)) {
                guard let range = Range(match.range(at: 1), in: command), let name = command[range].split(separator: "/").last else { continue }
                files.insert(String(name))
            }
        }

        /// Whether `text` has `file` in it as a name of its own and not as a part of another.
        private func names(_ file: String, in text: String) -> Bool {
            guard text.contains(file) else { return false }
            let before = file.first?.isLetter == true || file.first?.isNumber == true ? "(?<![A-Za-z0-9_-])" : ""
            return text.range(of: before + NSRegularExpression.escapedPattern(for: file) + "(?![A-Za-z0-9_-])", options: .regularExpression) != nil
        }

        static func strings(in value: Any) -> [String] {
            if let text = value as? String { return [text] }
            if let list = value as? [Any] { return list.flatMap(strings(in:)) }
            return (value as? [String: Any])?.values.flatMap(strings(in:)) ?? []
        }
    }

    /// The folder of a Thing's transcripts. It is hidden, and a hidden name is no path of the
    /// vault's (`VaultPath`), so no sync of this build or an earlier one reads it, sends it or
    /// takes it away: a transcript runs to many megabytes, and a file of the vault is one field
    /// of one record.
    static let folderName = ".agents"

    static func folder(of slug: String) -> VaultPath? {
        guard slug.wholeMatch(of: /[a-z0-9-]{1,40}/) != nil else { return nil }
        return VaultPath(checked: ["things", slug, folderName])
    }

    /// Whether a path under the memory's folder is the folder of a Thing's transcripts.
    static func isFolder(_ relative: String) -> Bool {
        relative.wholeMatch(of: /things\/[a-z0-9-]{1,40}\/\.agents/) != nil
    }

    /// Whether it is one of the files kept there.
    static func isKept(_ relative: String) -> Bool {
        relative.wholeMatch(of: /things\/[a-z0-9-]{1,40}\/\.agents\/agent-[A-Za-z0-9][A-Za-z0-9-]{0,63}\.(jsonl|meta\.json)/) != nil
    }
}

/// `ThingAgent.withoutSecrets` over a transcript that is still being added to: what was cleaned
/// before is remembered, so the lines added since can be cleaned alone.
public struct TranscriptCleaner {
    private var cleaning: ThingAgent.Cleaning
    private let base: (String) -> String
    private let learns: Bool
    /// A path whose own folders are no value, whatever printed them.
    private let sparing: String
    /// What the answers left out said, hidden wherever else it is (`learns`): a value answered before
    /// this device kept what it answers (`AnsweredSecrets`), or one it has let go since, is in no
    /// list of its secrets, and a later command may have it typed out.
    public private(set) var learned: Set<String>
    /// The lines of an answer up to which each is a value; of a longer one, those that look like a key.
    private static let linesMost = 200

    public init(hide: @escaping (String) -> String, learns: Bool = false, sparing: String = "", learned: Set<String> = []) {
        (base, self.learns, self.sparing, self.learned) = (hide, learns, sparing, learned)
        cleaning = ThingAgent.Cleaning(hide: hide)
        if !learned.isEmpty { cleaning.hide = Self.both(hide, learned) }
    }

    private static func both(_ hide: @escaping (String) -> String, _ learned: Set<String>) -> (String) -> String {
        let also = SecretHiding.hiding(learned.sorted())
        return { hide(also($0)) }
    }

    /// `text` as the transcript's own strings are cleaned.
    public func hidden(_ text: String) -> String { cleaning.hide(text) }

    /// Each line of an answer is a value, whole and after its first `=` and its first `:`, and so is
    /// each text in one that is JSON: a command can print more than one, and a secret can be a document.
    mutating func learn(_ answer: String) {
        guard learns else { return }
        var found = Set<String>()
        let marks = CharacterSet(charactersIn: " \t\"',;")
        let lines = answer.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        for line in lines where lines.count <= Self.linesMost || (!line.contains(" ") && !line.allSatisfy(\.isLetter)) {
            found.insert(line)
            found.insert(line.trimmingCharacters(in: marks))
            for mark in ["=", ":"] as [Character] {
                if let at = line.firstIndex(of: mark) { found.insert(line[line.index(after: at)...].trimmingCharacters(in: marks)) }
            }
        }
        if let document = try? JSONSerialization.jsonObject(with: Data(answer.utf8)) {
            found.formUnion(ThingAgent.Cleaning.strings(in: document).flatMap { [$0] + $0.split(whereSeparator: \.isNewline).map(String.init) })
        }
        // Shorter is not looked for (`SecretHiding.hiding`), and where one was put, and how the
        // command ended, is not one.
        found = found.filter {
            $0.count >= 6 && !$0.contains("/tool-results/") && !$0.contains("/tasks/") && $0.wholeMatch(of: /Exit code \d+/) == nil
                && !($0.hasPrefix("/") && sparing.hasPrefix($0))
        }
        guard !found.isSubset(of: learned) else { return }
        learned.formUnion(found)
        cleaning.hide = Self.both(base, learned)
    }

    /// The next lines of the transcript, cleaned.
    public mutating func clean(_ lines: Data) -> Data {
        var kept = Data()
        for line in lines.split(separator: UInt8(ascii: "\n")) {
            autoreleasepool {
                guard let entry = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any] else { return }
                let answers = Answers()
                if learns { cleaning.learn = { answers.said += ThingAgent.Cleaning.strings(in: $0) } }
                let clean = cleaning.entry(entry)
                answers.said.forEach { learn($0) }
                guard let data = try? JSONSerialization.data(withJSONObject: clean, options: [.withoutEscapingSlashes, .sortedKeys]) else { return }
                kept.append(data)
                kept.append(UInt8(ascii: "\n"))
            }
        }
        return kept
    }

    private final class Answers { var said: [String] = [] }

    /// Whether `name`, a file of a result Claude Code put aside, is one a secret was answered in.
    public func holdsSecret(_ name: String) -> Bool {
        cleaning.files.contains(String(name.prefix { $0 != "." }))
    }
}
