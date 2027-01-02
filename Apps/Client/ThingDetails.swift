#if os(iOS)
import SwiftUI
import TopoCore

/// What there is to read of a Thing in its folder beyond its text, its agents and its other files,
/// and what the shelf does to one.
struct ThingRecords: Sendable {
    /// Newest first; nil when the memory's folder cannot be read.
    var agents: @MainActor @Sendable (_ slug: String) async -> [ThingAgent]? = { _ in [] }
    var transcript: @MainActor @Sendable (ThingAgent) async -> Data? = { _ in nil }
    var file: @MainActor @Sendable (_ name: String, _ slug: String) async -> Data? = { _, _ in nil }
    var place: @MainActor @Sendable (_ slug: String, _ pinned: Bool?, _ archived: Bool?) async -> Bool = { _, _, _ in false }
    /// Nil once it is, or why it was not.
    var delete: @MainActor @Sendable (_ slug: String) async -> String? = { _ in "it cannot be deleted here" }
    /// The person's other devices hide their own copies of a deleted one, where no one folder is them all.
    var hidesElsewhere = false
}

extension EnvironmentValues {
    @Entry var thingRecords = ThingRecords()
}

/// A Thing's details, from the info button on its page: its brief, what it connects to and the
/// agents that worked on it, whose transcripts open to be read.
struct ThingDetails: View {
    var thing: Thing
    var keys = ThingKeys.keychain
    /// A key was taken away.
    var changed: () -> Void
    /// Nil until they have been read.
    @State private var agents: [ThingAgent]?
    @State private var unread = false
    /// The last steps of the newest agent kept.
    @State private var steps: [ThingWork.Step] = []
    @Environment(\.thingRecords) private var records
    @Environment(ThingWork.self) private var work: ThingWork?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let work, let agent = work.agent(of: thing.slug) ?? agents?.first {
                    Section {
                        TimelineView(.everyMinute) { time in
                            let latest = work.latest[thing.slug], state = work.state(of: thing.slug, at: time.date)
                            ThingWorkCard(agent: agent, state: state, pose: work.pose(of: thing.slug), steps: latest?.steps ?? steps,
                                          ended: latest?.ended ?? agent.changed,
                                          took: latest.flatMap { one in one.ended.flatMap { ThingWorkWords.took(from: one.began, to: $0) } }, now: time.date)
                        }
                    }
                }
                if thing.isBriefed, let brief = thing.files[Thing.brief] {
                    Section {
                        NavigationLink("What it's for") { ThingBrief(text: brief) }.accessibilityIdentifier("thing-brief")
                    }
                }
                if !thing.reaches.isEmpty { ThingConnections(thing: thing, keys: keys, changed: changed) }
                Section("Worked on by") {
                    if let agents {
                        ForEach(agents) { agent in
                            NavigationLink { AgentTranscript(agent: agent) } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(agent.title)
                                    Text(agent.changed, format: .dateTime.day().month().hour().minute())
                                        .font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                            .accessibilityIdentifier("thing-agent-\(agent.id)")
                        }
                        if agents.isEmpty { Text(unread ? "The memory can't be read right now." : "No agent's work is kept yet.").foregroundStyle(.secondary) }
                    } else {
                        ProgressView()
                    }
                }
            }
            .navigationTitle(thing.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .tint(Theme.primary)
        .task {
            let read = await records.agents(thing.slug)
            (agents, unread) = (read ?? [], read == nil)
            guard work?.latest[thing.slug] == nil, let agent = agents?.first, let transcript = await records.transcript(agent) else { return }
            steps = await Task.detached { ThingWork.steps(in: transcript, about: agent.about) }.value
        }
        .followsWork(work)
    }
}

extension ThingAgent {
    /// What it was started for, as a row and a title say it.
    var title: String { purpose.isEmpty ? "No description" : purpose.prefix(1).uppercased() + purpose.dropFirst() }
}

private struct ThingBrief: View {
    var text: String

    var body: some View {
        ScrollView { MarkdownText(source: text).frame(maxWidth: .infinity, alignment: .leading).padding() }
            .navigationTitle("What it's for")
            .navigationBarTitleDisplayMode(.inline)
    }
}

/// One agent's work, read as a conversation from its beginning.
struct AgentTranscript: View {
    var agent: ThingAgent
    @State private var conversation: AgentConversation?
    @State private var unread = false
    @State private var opened = WorkOpened()
    @Environment(\.thingRecords) private var records
    @Environment(\.look) private var look

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                ForEach(conversation?.parts ?? []) { part in
                    switch part.kind {
                    case .asked(let words): asked(words)
                    case .said(let words): MarkdownText(source: words).frame(maxWidth: .infinity, alignment: .leading)
                    case .did(let steps): WorkRow(steps: steps, live: false, held: opened)
                    }
                }
            }
            .padding()
        }
        .overlay {
            if unread {
                ContentUnavailableView("Can't be read", systemImage: "doc.questionmark", description: Text("The memory can't be read right now."))
            } else if let conversation, conversation.parts.isEmpty {
                ContentUnavailableView("Nothing was said", systemImage: "text.bubble")
            } else if conversation == nil {
                ProgressView()
            }
        }
        .navigationTitle(agent.title)
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("agent-transcript")
        .task {
            guard conversation == nil else { return }
            guard let data = await records.transcript(agent) else { return unread = true }
            let about = agent.about
            conversation = await Task.detached { AgentConversation(data, about: about) }.value
        }
    }

    /// What Topo asked, in the colour of what is neither the person's words nor a reply to them.
    private func asked(_ words: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Topo asked").font(.footnote).foregroundStyle(.secondary)
            Text(words).textSelection(.enabled)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay { RoundedRectangle(cornerRadius: 10).stroke(Theme.secondary, lineWidth: 1) }
    }
}
#endif
