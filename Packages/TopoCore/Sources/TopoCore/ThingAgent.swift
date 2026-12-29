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

    static func folder(of slug: String) -> VaultPath? {
        slug.contains("/") ? nil : VaultPath("things/\(slug)/agents")
    }

    /// Whether a path in the vault is a Thing's folder of transcripts.
    static func isFolder(_ relative: String) -> Bool {
        let parts = relative.split(separator: "/")
        return parts.count == 3 && parts[0] == "things" && parts[2] == "agents"
    }
}
