#if os(iOS)
import Foundation
import Observation
import SwiftUI
import TopoCore

/// Which Things an agent is at work on, and which had one (`docs/things.md`).
///
/// That one is at work is Claude Code's word for it, by the agent's id (`GuestSession`), and which
/// Thing it is for is in what the guest's home says of that id. So only the device whose guest
/// runs it knows; another has the transcripts that are kept, and shows a Thing with one as finished.
@MainActor @Observable
final class ThingWork {
    enum State: Equatable, Sendable {
        case busy, finished

        var label: String { self == .busy ? "An agent is working on it" : "An agent has finished" }
    }

    struct Latest: Equatable, Sendable {
        var working: ThingAgents.Working
        /// The last it did, oldest first.
        var steps: [WorkStep] = []
        var read: Date?
        var agent: ThingAgent { working.agent }
    }

    /// The Things with a transcript kept in their folder, as `Memory` last looked.
    var worked: Set<String> = []
    private(set) var busy: Set<String> = []
    /// The agent last seen at work on each Thing since the app started, at work still or not.
    private(set) var latest: [String: Latest] = [:]
    @ObservationIgnored var agents: ThingAgents?
    @ObservationIgnored private var looking: Task<Void, Never>?

    /// Claude Code can say an agent has begun before the files that say what it is for are there.
    static let tries = 10
    static let between = Duration.seconds(1)
    /// How often what a working agent has written is read, while it is shown.
    static let readEvery = Duration.seconds(3)
    nonisolated private static let stepsShown = 3
    /// How much of the end of a transcript the last steps are looked for in.
    nonisolated private static let tail = 256 << 10

    func state(of slug: String) -> State? {
        if busy.contains(slug) { return .busy }
        return latest[slug] != nil || worked.contains(slug) ? .finished : nil
    }

    /// The pose for what its agent is doing: the last tool it called, and thinking before the first.
    func pose(of slug: String) -> MascotState.Activity {
        guard busy.contains(slug) else { return .idle }
        guard case .call(let name, let summary, _)? = latest[slug]?.steps.last?.kind else { return .thinking }
        return MascotMapping.activity(tool: name, path: summary) ?? .thinking
    }

    /// The agents at work now, whosever they are.
    func running(_ ids: Set<String>) {
        busy = busy.filter { latest[$0].map { ids.contains($0.agent.id) } ?? false }
        looking?.cancel()
        guard let agents else { return }
        looking = Task {
            // What the ones that have just ended did last.
            await readSteps()
            guard !ids.isEmpty else { return }
            for _ in 0..<Self.tries {
                let found = await Task.detached { agents.working().filter { ids.contains($0.agent.id) } }.value
                guard !Task.isCancelled else { return }
                // The last to write, where a Thing has two.
                for one in found.sorted(by: { $0.agent.changed < $1.agent.changed }) where latest[one.agent.slug]?.agent.id != one.agent.id {
                    latest[one.agent.slug] = Latest(working: one)
                }
                let now = Set(found.map(\.agent.slug))
                if busy != now { busy = now }
                // One of no Thing is never found, so it is not looked for without end.
                if found.count == ids.count { break }
                do { try await Task.sleep(for: Self.between) } catch { return }
            }
        }
    }

    /// The login is over, and its Things with it.
    func forget() {
        looking?.cancel()
        (busy, latest, worked) = ([], [:], [])
    }

    /// Reads what the agents at work go on writing, until it is called off.
    func follow() async {
        while !busy.isEmpty, !Task.isCancelled {
            await readSteps()
            try? await Task.sleep(for: Self.readEvery)
        }
    }

    private func readSteps() async {
        guard let agents else { return }
        for (slug, one) in latest {
            let (id, folder, about) = (one.agent.id, one.working.folder, one.agent.about), name = ThingAgent.transcript(id)
            let read = one.read
            let steps = await Task.detached { () -> (Date, [WorkStep])? in
                guard let changed = HomeFile.facts(named: name, in: folder, under: agents.home)?.changed else { return nil }
                // A time is to the second, so one just written may have been written again since.
                if let read, changed < read.addingTimeInterval(-1) { return nil }
                let now = Date()
                // Hidden as in a kept one, and nothing while what to hide cannot be read.
                guard let written = HomeFile.read(named: name, in: folder, under: agents.home, last: Self.tail), let secrets = await agents.secrets() else { return nil }
                return (now, Self.steps(in: ThingAgent.withoutSecrets(written, hide: ThingAgents.hiding(secrets)), about: about))
            }.value
            guard let steps, latest[slug]?.agent.id == id else { continue }
            latest[slug]?.read = steps.0
            if latest[slug]?.steps != steps.1 { latest[slug]?.steps = steps.1 }
        }
    }

    /// The last calls a transcript, or the end of one, has.
    nonisolated static func steps(in transcript: Data, about: String) -> [WorkStep] {
        AgentConversation(transcript, about: about).parts
            .flatMap { part -> [WorkStep] in if case .did(let steps) = part.kind { steps } else { [] } }
            .filter(\.isCall).suffix(stepsShown)
            .map { step in
                var step = step
                // What is shown is the call and not what it was given or brought back.
                if case .call(let name, let summary, _) = step.kind { step.kind = .call(name: name, summary: summary, input: "") }
                step.outcome = nil
                return step
            }
    }
}

extension View {
    /// Has what the agents at work are doing read while this is on the screen.
    func followsWork(_ work: ThingWork?) -> some View { modifier(FollowsWork(work: work)) }
}

private struct FollowsWork: ViewModifier {
    var work: ThingWork?
    @Environment(\.thingIsShown) private var isShown
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        content.task(id: isShown && phase != .background ? work?.busy ?? [] : []) {
            if isShown, phase != .background { await work?.follow() }
        }
    }
}

/// What a Thing's agent is doing or did last, at the top of its details.
struct ThingWorkCard: View {
    var state: ThingWork.State
    var pose: MascotState.Activity
    var agent: ThingAgent
    var steps: [WorkStep]
    @Environment(\.look) private var look

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            HalfTopo(pose: pose).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(state == .busy ? "Working on it now" : "Finished").font(.headline)
                Text(agent.title).foregroundStyle(.secondary)
                ForEach(steps) { step in
                    if case .call(let name, let summary, _) = step.kind {
                        HStack(alignment: .firstTextBaseline, spacing: look.work.lineSpacing) {
                            Text(step.glyph).font(look.work.glyphFont).accessibilityHidden(true)
                            Text(summary.isEmpty ? name : summary).lineLimit(1).truncationMode(.middle)
                        }
                        .font(look.work.font)
                        .foregroundStyle(look.work.ink)
                    }
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("thing-work")
    }
}
#endif
