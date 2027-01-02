#if os(iOS)
import Foundation
import Observation
import SwiftUI
import TopoCore
import TopoUserland

/// Which Things an agent is at work on, and which had one (`docs/things.md`).
///
/// That one is at work is Claude Code's word for it, by the agent's id (`GuestSession`), and which
/// Thing it is for is in what the guest's home says of that id. So only the device whose guest
/// runs it knows; another has the transcripts that are kept, and goes by when those were last written.
@MainActor @Observable
final class ThingWork {
    enum State: Equatable, Sendable {
        case busy(since: Date)
        case finished(at: Date)
        var isBusy: Bool { if case .busy = self { true } else { false } }
    }

    /// One call an agent made.
    struct Step: Identifiable, Equatable, Sendable {
        var id: String
        var name: String
        var summary: String
        var at: Date?
    }

    struct Latest: Equatable, Sendable {
        var working: ThingAgents.Working
        var began: Date
        var ended: Date?
        /// The last it did, newest first.
        var steps: [Step] = []
        var read: Date?
        var agent: ThingAgent { working.agent }
    }

    /// The newest agent with a transcript kept in each Thing's folder, as `Memory` last looked.
    var kept: [String: ThingAgent] = [:]
    private(set) var busy: Set<String> = []
    /// The agents Claude Code has running, whosever they are.
    @ObservationIgnored private var ids: Set<String> = []
    /// The agent last seen at work on each Thing since the app started, at work still or not.
    private(set) var latest: [String: Latest] = [:]
    @ObservationIgnored var agents: ThingAgents?
    @ObservationIgnored private var looking: Task<Void, Never>?

    /// How long Topo stays by a Thing its agent has finished with.
    static let lingers: TimeInterval = 60 * 60
    /// Claude Code can say an agent has begun before the files that say what it is for are there.
    static let tries = 10
    static let between = Duration.seconds(1)
    /// How often what a working agent has written is read, while it is shown.
    static let readEvery = Duration.seconds(3)
    nonisolated private static let stepsShown = 4
    /// How much of the end of a transcript the last steps are looked for in.
    nonisolated private static let tail = 256 << 10

    /// Nil with no agent at work and none that finished within the hour.
    func state(of slug: String, at now: Date = .now) -> State? {
        if busy.contains(slug), let latest = latest[slug] { return .busy(since: latest.began) }
        guard let ended = [latest[slug]?.ended, kept[slug]?.changed].compactMap(\.self).max(), now.timeIntervalSince(ended) < Self.lingers else { return nil }
        return .finished(at: ended)
    }

    /// The agent at work, or the last there was.
    func agent(of slug: String) -> ThingAgent? { latest[slug]?.agent ?? kept[slug] }

    /// The pose for what its agent is doing: the last tool it called, and thinking before the first.
    func pose(of slug: String) -> MascotState.Activity {
        guard busy.contains(slug) else { return .idle }
        guard let step = latest[slug]?.steps.first else { return .thinking }
        return MascotMapping.activity(tool: step.name, path: step.summary) ?? .thinking
    }

    /// The agents at work now, whosever they are.
    func running(_ ids: Set<String>) {
        self.ids = ids
        for slug in busy where !(latest[slug].map { ids.contains($0.agent.id) } ?? false) {
            latest[slug]?.ended = .now
            busy.remove(slug)
        }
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
                for one in Dictionary(found.map { ($0.agent.slug, $0) }, uniquingKeysWith: { $0.agent.changed < $1.agent.changed ? $1 : $0 }).values {
                    let slug = one.agent.slug
                    if latest[slug]?.agent.id != one.agent.id || latest[slug]?.ended != nil { latest[slug] = Latest(working: one, began: .now) }
                    busy.insert(slug)
                }
                // One of no Thing is never found, so it is not looked for without end.
                if found.count == ids.count { break }
                do { try await Task.sleep(for: Self.between) } catch { return }
            }
            await readSteps()
        }
    }

    /// Whether this device's mind has an agent at work on it, looked at now and not as it was last drawn.
    /// A yes is right; a no is not proof, with an agent that has only begun, or one on another device.
    func isAtWork(on slug: String) async -> Bool {
        if busy.contains(slug) { return true }
        guard let agents, !ids.isEmpty else { return false }
        let ids = ids
        return await Task.detached { agents.working().contains { ids.contains($0.agent.id) && $0.agent.slug == slug } }.value
    }

    /// The Thing was deleted, and one made under its name later is another.
    func forget(_ slug: String) {
        busy.remove(slug)
        (latest[slug], kept[slug]) = (nil, nil)
    }

    /// The login is over, and its Things with it.
    func forget() {
        looking?.cancel()
        ids = []
        (busy, latest, kept) = ([], [:], [:])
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
            let steps = await Task.detached { () -> (Date, [Step])? in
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

    /// The last calls a transcript, or the end of one, has, newest first. A fork's has the call that made it too.
    nonisolated static func steps(in transcript: Data, about: String) -> [Step] {
        let made = ((try? JSONSerialization.jsonObject(with: Data(about.utf8))) as? [String: Any])?["toolUseId"] as? String
        var steps: [Step] = []
        for line in transcript.split(separator: UInt8(ascii: "\n")).reversed() {
            guard let entry = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any], entry["type"] as? String == "assistant" else { continue }
            let at = (entry["timestamp"] as? String).flatMap { try? Date($0, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) }
            for case .toolInput(let id, let name, let summary, _) in StreamJSON.events(in: String(decoding: line, as: UTF8.self)).reversed() where id != made {
                steps.append(Step(id: id, name: name, summary: summary, at: at))
                if steps.count == stepsShown { return steps }
            }
        }
        return steps
    }
}

/// The words for an agent's work on a Thing.
enum ThingWorkWords {
    static func line(_ state: ThingWork.State, _ agent: ThingAgent, now: Date) -> String {
        switch state {
        case .busy(let since): "\(agent.title) · \(length(from: since, to: now))"
        case .finished(let at): "Finished \(ago(at, now: now))"
        }
    }

    static func doing(_ pose: MascotState.Activity) -> String { pose == .idle ? "Working" : pose.rawValue.capitalized }

    static func length(from: Date, to: Date) -> String { took(from: from, to: to) ?? "just started" }

    /// Nil under a minute, which is not worth telling of work that is over.
    static func took(from: Date, to: Date) -> String? {
        let seconds = to.timeIntervalSince(from)
        guard seconds >= 60 else { return nil }
        return Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated, maximumUnitCount: 1))
    }

    static func ago(_ date: Date, now: Date) -> String {
        guard now.timeIntervalSince(date) >= 60 else { return "just now" }
        let words = RelativeDateTimeFormatter()
        (words.unitsStyle, words.dateTimeStyle) = (.short, .named)
        return words.localizedString(for: date, relativeTo: now)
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

/// At the top of a Thing's details: Topo, what its agent is for, for how long it has been at work or
/// when it finished, and the last it did. With none about, when the last one finished.
struct ThingWorkCard: View {
    var agent: ThingAgent
    var state: ThingWork.State?
    var pose: MascotState.Activity
    var steps: [ThingWork.Step]
    /// When the last one finished, and how long it took where that is known.
    var ended: Date
    var took: String?
    var now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                if state != nil { HalfTopo(pose: pose, model: agent.model).accessibilityHidden(true) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(state == nil ? "No agent is at work" : agent.title).font(.headline)
                    Text(words).font(.footnote).foregroundStyle(.secondary)
                }
            }
            if state != nil {
                ForEach(steps) { step in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        if let at = step.at { Text(at, format: .dateTime.hour().minute()).monospacedDigit().foregroundStyle(.secondary) }
                        Text(step.summary.isEmpty ? step.name : step.summary).lineLimit(1).truncationMode(.middle)
                            .fontWeight(step == steps.first && state?.isBusy == true ? .semibold : nil)
                    }
                    .font(.footnote)
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("thing-work")
    }

    private var words: String {
        switch state {
        case .busy(let since): "\(ThingWorkWords.doing(pose)) · \(ThingWorkWords.length(from: since, to: now))"
        case .finished(let at): "Finished \(ThingWorkWords.ago(at, now: now))" + (took.map { " · took \($0)" } ?? "")
        case nil: "The last one finished \(ThingWorkWords.ago(ended, now: now))."
        }
    }
}

extension ThingAgent {
    /// The model it runs on, which is his head.
    var model: String? { ((try? JSONSerialization.jsonObject(with: Data(about.utf8))) as? [String: Any])?["model"] as? String }
}
#endif
