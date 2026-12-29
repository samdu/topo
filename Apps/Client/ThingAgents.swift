import Foundation
import TopoCore

/// The agents that worked on the person's Things, in the guest's home: their transcripts are
/// kept in each Thing's folder from here, and put back here for one to be gone on with
/// (`docs/things.md`).
///
/// Claude Code keeps an agent at `.claude/projects/<folder>/<session>/subagents/agent-<id>.jsonl`,
/// with `agent-<id>.meta.json` beside it, and `SendMessage` finds it by its id in the session
/// that asks. That is its layout as it is, and not one it documents.
struct ThingAgents: Sendable {
    /// The guest's home, as the app sees it.
    let home: URL
    /// Hides every credential of a known form in a string of a transcript, since what is kept may
    /// be in iCloud Drive.
    let hide: @Sendable (String) -> String
    /// How long a transcript lies unchanged before it is kept while its agent has not said it is
    /// done: one cut off with its process never does.
    static let quiet: TimeInterval = 60

    struct Working: Equatable, Sendable {
        var agent: ThingAgent
        var transcript: URL
        var isDone: Bool
    }

    /// Every agent of a Thing in the guest's home, the newest copy of one that is in two sessions.
    func working() -> [Working] {
        var found: [String: Working] = [:]
        for session in folders(in: projects).flatMap(folders(in:)) {
            let folder = session.appending(path: "subagents")
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? [] {
                guard let id = ThingAgent.id(ofAbout: name), let about = try? String(contentsOf: folder.appending(path: name), encoding: .utf8) else { continue }
                let transcript = folder.appending(path: ThingAgent.transcript(id))
                guard let attributes = try? FileManager.default.attributesOfItem(atPath: transcript.path(percentEncoded: false)),
                      let changed = attributes[.modificationDate] as? Date, let bytes = attributes[.size] as? Int,
                      let agent = ThingAgent(id: id, about: about, changed: changed, bytes: bytes) else { continue }
                if let other = found[id], other.agent.changed >= agent.changed { continue }
                let isDone = ((try? JSONSerialization.jsonObject(with: Data(about.utf8))) as? [String: Any])?["finished"] as? Bool ?? false
                found[id] = Working(agent: agent, transcript: transcript, isDone: isDone)
            }
        }
        return found.values.sorted { $0.agent.id < $1.agent.id }
    }

    /// Keeps in each Thing's folder what its agents have written since it was last kept.
    func keep(for things: Set<String>, in mirror: VaultMirror, now: Date) async {
        var kept: [String: [ThingAgent]] = [:]
        for one in working() where things.contains(one.agent.slug) && (one.isDone || now.timeIntervalSince(one.agent.changed) >= Self.quiet) {
            let slug = one.agent.slug
            if kept[slug] == nil { kept[slug] = (try? await mirror.agents(of: slug)) ?? [] }
            if let old = kept[slug]?.first(where: { $0.id == one.agent.id }),
               old.changed >= one.agent.changed { continue }
            guard let transcript = try? Data(contentsOf: one.transcript) else { continue }
            _ = try? await mirror.keep(one.agent, transcript: ThingAgent.withoutSecrets(transcript, hide: hide))
        }
    }

    enum Trouble: Error { case noSession }

    /// Puts an agent's transcript where `session` finds it. One the session has already, as new
    /// or newer, is left as it is.
    func putBack(_ agent: ThingAgent, transcript: Data, in session: String) throws {
        guard ThingAgent.isID(session),
              let project = folders(in: projects).first(where: { FileManager.default.fileExists(atPath: $0.appending(path: "\(session).jsonl").path(percentEncoded: false)) })
        else { throw Trouble.noSession }
        let folder = project.appending(path: "\(session)/subagents")
        let file = folder.appending(path: ThingAgent.transcript(agent.id))
        let there = try? FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))[.modificationDate] as? Date
        if let there, there.timeIntervalSince1970.rounded(.down) >= agent.changed.timeIntervalSince1970 { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try transcript.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: agent.changed], ofItemAtPath: file.path(percentEncoded: false))
        try Data(agent.about.utf8).write(to: folder.appending(path: ThingAgent.about(agent.id)), options: .atomic)
    }

    private var projects: URL { home.appending(path: ".claude/projects") }

    private func folders(in url: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
    }
}
