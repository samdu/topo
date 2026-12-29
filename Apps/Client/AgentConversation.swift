#if os(iOS)
import Foundation
import TopoCore
import TopoUserland

/// An agent's transcript as a conversation: what it was asked, what it said, and each run of tool
/// calls between, as the chat's work rows draw them. The rest of what Claude Code writes there, its
/// own instructions and notices among it, is left out.
struct AgentConversation: Equatable, Sendable {
    struct Part: Identifiable, Equatable, Sendable {
        enum Kind: Equatable, Sendable {
            /// By Topo, or by the person through it.
            case asked(String)
            case said(String)
            case did([WorkStep])
        }
        let id: Int
        var kind: Kind
    }

    private(set) var parts: [Part] = []

    /// `about` is Claude Code's JSON about the agent, which says which call of the conversation it
    /// was forked from holds what it was asked.
    init(_ transcript: Data, about: String) {
        let call = ((try? JSONSerialization.jsonObject(with: Data(about.utf8))) as? [String: Any])?["toolUseId"] as? String
        var calls: [String: (part: Int, step: Int)] = [:]
        var message: String?
        for line in transcript.split(separator: UInt8(ascii: "\n")) {
            guard let entry = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any] else { continue }
            switch entry["type"] as? String {
            case "user", "attachment":
                if let words = Self.asked(entry) {
                    add(.asked(words))
                    message = nil
                }
            case "assistant":
                if let call, let prompt = Self.prompt(of: call, in: entry) {
                    add(.asked(prompt))
                    continue
                }
            default: continue
            }
            for event in StreamJSON.events(in: String(decoding: line, as: UTF8.self)) {
                switch event {
                case .text(let text, let id):
                    // The blocks of one message are one thing said.
                    if let id, id == message, case .said(let before)? = parts.last?.kind {
                        parts[parts.count - 1].kind = .said(before + text)
                    } else {
                        add(.said(text))
                    }
                    message = id
                case .toolInput(let id, let name, let summary, let input):
                    let step = WorkStep(id: id, kind: .call(name: name, summary: summary, input: input))
                    if case .did(let steps)? = parts.last?.kind { parts[parts.count - 1].kind = .did(steps + [step]) } else { add(.did([step])) }
                    if case .did(let steps)? = parts.last?.kind { calls[id] = (parts.count - 1, steps.count - 1) }
                case .toolResult(let isError, let text, let id?):
                    guard let at = calls[id], case .did(var steps) = parts[at.part].kind else { continue }
                    steps[at.step].outcome = .init(ok: !isError, bytes: text.utf8.count, text: ToolStep.cap(text, ToolStep.resultMax).text)
                    parts[at.part].kind = .did(steps)
                default: continue
                }
            }
        }
    }

    private mutating func add(_ kind: Part.Kind) { parts.append(Part(id: parts.count, kind: kind)) }

    /// What Claude Code puts before and after a message sent to an agent at work.
    private static let relayed = "The coordinator sent a message while you were working:\n"
    private static let relayedEnd = "Address this before completing your current task."

    /// The words an entry asks with: the first message, one sent later, or one taken up in the
    /// middle of a turn; nil for a tool's result, a note of Claude Code's own, its summary of what
    /// went before or a task's notice.
    private static func asked(_ entry: [String: Any]) -> String? {
        var words: String?
        if let attachment = entry["attachment"] as? [String: Any] {
            guard attachment["type"] as? String == "queued_command" else { return nil }
            words = attachment["prompt"] as? String
        } else {
            let origin = (entry["origin"] as? [String: Any])?["kind"] as? String
            guard entry["isCompactSummary"] as? Bool != true, origin != "task-notification", entry["isMeta"] as? Bool != true || origin == "coordinator" else { return nil }
            let content = (entry["message"] as? [String: Any])?["content"]
            words = content as? String ?? {
                let blocks = (content as? [Any] ?? []).compactMap { $0 as? [String: Any] }
                guard !blocks.contains(where: { $0["type"] as? String == "tool_result" }) else { return nil }
                return blocks.compactMap { $0["text"] as? String }.joined(separator: "\n\n")
            }()
        }
        guard var words, !words.hasPrefix("<task-notification>") else { return nil }
        words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        if words.hasPrefix(relayed) {
            words.removeFirst(relayed.count)
            if words.hasSuffix(relayedEnd) { words.removeLast(relayedEnd.count) }
            words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return words.isEmpty ? nil : words
    }

    private static func prompt(of call: String, in entry: [String: Any]) -> String? {
        ((entry["message"] as? [String: Any])?["content"] as? [Any] ?? []).lazy
            .compactMap { $0 as? [String: Any] }
            .first { $0["type"] as? String == "tool_use" && $0["id"] as? String == call }
            .flatMap { ($0["input"] as? [String: Any])?["prompt"] as? String }
    }
}
#endif
