#if os(iOS)
import Foundation
import TopoCore

/// The agents that worked on the person's Things, in the guest's home: their transcripts are
/// kept in each Thing's folder from here, and put back here for one to be gone on with
/// (`docs/things.md`).
///
/// Claude Code keeps an agent at `.claude/projects/<folder>/<session>/subagents/agent-<id>.jsonl`,
/// with `agent-<id>.meta.json` beside it, and `SendMessage` finds it by its id in the session
/// that asks. That is its layout as it is, and not one it documents.
///
/// The home is the guest's to write in, so all of it is reached with no link followed (`HomeFile`).
struct ThingAgents: Sendable {
    /// The guest's home, as the app sees it.
    let home: URL
    /// Every key and token the app holds and each value the guest was answered, hidden in what is kept as
    /// it is and as an address, a JSON string or base64 writes it.
    /// Nil when they cannot be read, and then nothing is kept.
    let secrets: @Sendable () async -> [String]?
    /// How long a transcript lies unchanged before it is kept while its agent has not said it is
    /// done: one cut off with its process never does.
    static let quiet: TimeInterval = 60

    struct Working: Equatable, Sendable {
        var agent: ThingAgent
        /// The folder it is in, down from the home.
        var folder: [String]
        var isDone: Bool
    }

    /// Every agent of a Thing in the guest's home, the newest copy of one that is in two sessions.
    func working() -> [Working] {
        var found: [String: Working] = [:]
        for session in folders(in: Self.projects).flatMap(folders(in:)) {
            let folder = session + ["subagents"]
            for (id, about) in Self.said(in: folder, under: home) {
                guard let facts = HomeFile.facts(named: ThingAgent.transcript(id), in: folder, under: home),
                      let agent = ThingAgent(id: id, about: about, changed: facts.changed, bytes: facts.bytes) else { continue }
                if let other = found[id], other.agent.changed >= agent.changed { continue }
                let isDone = ((try? JSONSerialization.jsonObject(with: Data(about.utf8))) as? [String: Any])?["finished"] as? Bool ?? false
                found[id] = Working(agent: agent, folder: folder, isDone: isDone)
            }
        }
        return found.values.sorted { $0.agent.id < $1.agent.id }
    }

    /// Keeps in each Thing's folder what its agents have written since it was last kept, answering
    /// what could not be.
    @discardableResult
    func keep(for things: Set<String>, in mirror: VaultMirror, now: Date) async -> [String] {
        var kept: [String: [ThingAgent]] = [:], refused: [String] = []
        for one in working() where things.contains(one.agent.slug) && (one.isDone || now.timeIntervalSince(one.agent.changed) >= Self.quiet) {
            guard !Task.isCancelled else { break }
            let slug = one.agent.slug
            do {
                if kept[slug] == nil { kept[slug] = try await mirror.agents(of: slug) }
                if let old = kept[slug]?.first(where: { $0.id == one.agent.id }), old.changed >= one.agent.changed { continue }
                // The transcript first, so a value answered meanwhile is not in it and unknown.
                let read = HomeFile.read(named: ThingAgent.transcript(one.agent.id), in: one.folder, under: home)
                guard let secrets = await secrets() else { return refused + ["the keys to leave out cannot be read"] }
                // A sign-out takes the transcripts away before it forgets what was answered or given, so with
                // this one there still, those were read whole. The connections' tokens go first, by when the
                // pass this is in has been cancelled, which `VaultMirror.keep` looks at.
                guard HomeFile.facts(named: ThingAgent.transcript(one.agent.id), in: one.folder, under: home) != nil else { continue }
                let hide = Self.hiding(secrets)
                guard let transcript = read, let agent = one.agent.withoutSecrets(hide: hide),
                      try await mirror.keep(agent, transcript: ThingAgent.withoutSecrets(transcript, hide: hide)) else {
                    refused.append(one.agent.id)
                    continue
                }
            } catch {
                refused.append("\(one.agent.id): \(error)")
            }
        }
        return refused
    }

    /// `SecretHiding.hiding`, as the transcripts here are kept.
    static func hiding(_ secrets: [String]) -> @Sendable (String) -> String { SecretHiding.hiding(secrets) }

    enum Trouble: Error { case noSession, leftBehind }

    /// Takes away every Thing's agent from the guest's home, in every session: at a sign-out, when what
    /// hides the secrets in one goes too, and it would be kept again with them for the next login. Throws
    /// when one is left.
    func forget() throws {
        for session in folders(in: Self.projects).flatMap(folders(in:)) {
            let folder = session + ["subagents"]
            for (id, _) in Self.said(in: folder, under: home) {
                // The transcript first: without it the other names no agent.
                for name in [ThingAgent.transcript(id), ThingAgent.about(id)] { HomeFile.remove(named: name, in: folder, under: home) }
            }
        }
        guard working().isEmpty else { throw Trouble.leftBehind }
    }

    /// What is said of each agent of a Thing in `folder`, by its id.
    private static func said(in folder: [String], under home: URL) -> [(id: String, about: String)] {
        HomeFile.entries(in: folder, under: home).compactMap { entry in
            guard let id = ThingAgent.id(ofAbout: entry.name), let about = HomeFile.read(named: entry.name, in: folder, under: home).map({ String(decoding: $0, as: UTF8.self) }),
                  ThingAgent(id: id, about: about, changed: .distantPast, bytes: 0) != nil else { return nil }
            return (id, about)
        }
    }

    /// Puts an agent's transcript where `session` finds it: the one kept, or the guest's own of another
    /// session where that is as new or newer, which has what was said since. One the session has
    /// already, as new or newer, is left as it is.
    func putBack(_ agent: ThingAgent, transcript: Data, in session: String) throws {
        guard ThingAgent.isID(session), ThingAgent.isID(agent.id),
              let project = folders(in: Self.projects).first(where: { HomeFile.facts(named: "\(session).jsonl", in: $0, under: home) != nil })
        else { throw Trouble.noSession }
        let folder = project + [session, "subagents"], name = ThingAgent.transcript(agent.id)
        var agent = agent, transcript = transcript
        if let own = working().first(where: { $0.agent.id == agent.id && $0.agent.slug == agent.slug }), own.agent.changed >= agent.changed,
           let newer = HomeFile.read(named: name, in: own.folder, under: home) {
            (agent, transcript) = (own.agent, newer)
        }
        if let there = HomeFile.facts(named: name, in: folder, under: home), there.changed >= agent.changed { return }
        // The transcript last, since it is what says the agent is there.
        try HomeFile.replace(Data(agent.about.utf8), named: ThingAgent.about(agent.id), in: folder, under: home, dated: agent.changed)
        try HomeFile.replace(transcript, named: name, in: folder, under: home, dated: agent.changed)
    }

    private static let projects = [".claude", "projects"]

    private func folders(in folder: [String]) -> [[String]] {
        HomeFile.entries(in: folder, under: home).filter(\.isFolder).map { folder + [$0.name] }
    }
}
#endif
