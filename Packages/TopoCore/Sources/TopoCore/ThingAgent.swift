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

    /// The id in the name of a file that says what an agent is.
    public static func id(ofAbout name: String) -> String? {
        guard let match = name.wholeMatch(of: /agent-(.+)\.meta\.json/), isID(String(match.1)) else { return nil }
        return String(match.1)
    }

    /// The commands whose answer is a secret by what they are.
    private static let answersSecret = #"\btopo\s+(secret|github\s+(token|credential))\b"#
    /// A file Claude Code puts a result in, one too long or of a command in the background: the
    /// last name on its path, without its ending.
    private static let resultFile = #"(?<=/tasks/|/tool-results/)[A-Za-z0-9_-]{6,}"#

    /// A transcript as it may be kept where the person's files are: `hide` over every string in
    /// it, and what a command that answers a secret answered left out, with what was read later
    /// from a file Claude Code put that answer in. It works line by line on what the JSON holds
    /// and not on its text, so what is kept is JSON still; a line that is not, the last of an
    /// agent cut off, is left out. A secret `hide` does not know that a command printed some
    /// other way stays.
    public static func withoutSecrets(_ transcript: Data, hide: @escaping (String) -> String) -> Data {
        var cleaning = Cleaning(hide: hide)
        var kept = Data()
        for line in transcript.split(separator: UInt8(ascii: "\n")) {
            autoreleasepool {
                guard let entry = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                      let data = try? JSONSerialization.data(withJSONObject: cleaning.entry(entry), options: [.withoutEscapingSlashes]) else { return }
                kept.append(data)
                kept.append(UInt8(ascii: "\n"))
            }
        }
        return kept
    }

    /// The agent with `hide` over what is said about it; nil when that no longer names its Thing.
    public func withoutSecrets(hide: @escaping (String) -> String) -> ThingAgent? {
        guard let read = (try? JSONSerialization.jsonObject(with: Data(about.utf8))) as? [String: Any] else { return nil }
        var cleaning = Cleaning(hide: hide)
        guard let data = try? JSONSerialization.data(withJSONObject: cleaning.entry(read), options: [.withoutEscapingSlashes, .sortedKeys]) else { return nil }
        return ThingAgent(id: id, slug: slug, about: String(decoding: data, as: UTF8.self), changed: changed, bytes: bytes)
    }

    static let leftOut = "[left out: a secret]"

    private struct Cleaning {
        let hide: (String) -> String
        /// The calls whose answers are left out, by id, and the files those answers are in.
        var calls: Set<String> = []
        var files: Set<String> = []

        mutating func entry(_ entry: [String: Any]) -> [String: Any] {
            var entry = entry
            // Claude Code keeps a result a second time beside the message.
            if let second = entry["toolUseResult"], results(in: entry).contains(where: calls.contains) {
                note(filesIn: second)
                entry["toolUseResult"] = ThingAgent.leftOut
            }
            return cleaned(entry) as? [String: Any] ?? [:]
        }

        private func results(in entry: [String: Any]) -> [String] {
            ((entry["message"] as? [String: Any])?["content"] as? [Any] ?? []).compactMap { ($0 as? [String: Any])?["tool_use_id"] as? String }
        }

        private mutating func cleaned(_ value: Any) -> Any {
            if let text = value as? String { return hide(text) }
            if let list = value as? [Any] { return list.map { cleaned($0) } }
            guard var object = value as? [String: Any] else { return value }
            if object["type"] as? String == "tool_use", let id = object["id"] as? String, let input = object["input"],
               strings(in: input).contains(where: { text in
                   text.range(of: ThingAgent.answersSecret, options: .regularExpression) != nil || files.contains { text.contains($0) }
               }) { calls.insert(id) }
            if let id = object["tool_use_id"] as? String, calls.contains(id), let content = object["content"] {
                note(filesIn: content)
                object["content"] = ThingAgent.leftOut
            }
            var clean: [String: Any] = [:]
            // The model's own signature is checked when it is sent back, and holds no words.
            for (key, value) in object { clean[key] = key == "signature" ? value : cleaned(value) }
            return clean
        }

        private mutating func note(filesIn value: Any) {
            for text in strings(in: value) {
                var from = text.startIndex
                while let found = text.range(of: ThingAgent.resultFile, options: .regularExpression, range: from..<text.endIndex) {
                    files.insert(String(text[found]))
                    from = found.upperBound
                }
            }
        }

        private func strings(in value: Any) -> [String] {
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
