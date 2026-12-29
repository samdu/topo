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

    /// A transcript as it may be kept where the person's files are: `hide` over every string in
    /// it, and what a command that answers a secret answered left out. It works line by line on
    /// what the JSON holds and not on its text, so what is kept is JSON still; a line that is not,
    /// the last of an agent cut off, is left out. A secret of no known form that a command
    /// printed some other way stays.
    public static func withoutSecrets(_ transcript: Data, hide: (String) -> String) -> Data {
        var secret: Set<String> = []
        var kept = Data()
        for line in transcript.split(separator: UInt8(ascii: "\n")) {
            guard let entry = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any] else { continue }
            var clean = cleaned(entry, secret: &secret, hide: hide) as? [String: Any] ?? [:]
            // Claude Code keeps a result a second time beside the message.
            if clean["toolUseResult"] != nil, results(in: entry).contains(where: secret.contains) { clean["toolUseResult"] = Self.leftOut }
            guard let data = try? JSONSerialization.data(withJSONObject: clean, options: [.withoutEscapingSlashes]) else { continue }
            kept.append(data)
            kept.append(UInt8(ascii: "\n"))
        }
        return kept
    }

    static let leftOut = "[left out: a secret]"

    private static func results(in entry: [String: Any]) -> [String] {
        ((entry["message"] as? [String: Any])?["content"] as? [Any] ?? []).compactMap { ($0 as? [String: Any])?["tool_use_id"] as? String }
    }

    private static func cleaned(_ value: Any, secret: inout Set<String>, hide: (String) -> String) -> Any {
        if let text = value as? String { return hide(text) }
        if let list = value as? [Any] { return list.map { cleaned($0, secret: &secret, hide: hide) } }
        guard var object = value as? [String: Any] else { return value }
        if object["type"] as? String == "tool_use", let id = object["id"] as? String,
           let command = (object["input"] as? [String: Any])?["command"] as? String,
           command.range(of: answersSecret, options: .regularExpression) != nil { secret.insert(id) }
        if let id = object["tool_use_id"] as? String, secret.contains(id), object["content"] != nil { object["content"] = leftOut }
        // The model's own signature is checked when it is sent back, and holds no words.
        return Dictionary(uniqueKeysWithValues: object.map { ($0.key, $0.key == "signature" ? $0.value : cleaned($0.value, secret: &secret, hide: hide)) })
    }

    static func folder(of slug: String) -> VaultPath? {
        slug.contains("/") ? nil : VaultPath("things/\(slug)/agents")
    }

    /// Whether a path in the vault is a Thing's folder of transcripts.
    static func isFolder(_ relative: String) -> Bool {
        let parts = relative.split(separator: "/")
        return parts.count == 3 && parts[0] == "things" && parts[2] == "agents"
    }
}
