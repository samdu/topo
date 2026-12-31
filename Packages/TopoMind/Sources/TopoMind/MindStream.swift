import Foundation
import TopoCore

/// One event of Claude Code's `--output-format stream-json --verbose` output, as far as the Mac's
/// mind reads it. The rules are the phone's (`StreamJSON` in TopoUserland, which is iOS-only and so
/// not linked here): a sub-agent's line and a message Claude Code wrote in the model's place carry
/// none of the reply's words, and a turn is the app's from its input's echo
/// (`--replay-user-messages`) to its result.
enum MindEvent: Sendable, Equatable {
    /// `system`/`init`: the session and the model of the turn about to begin.
    case started(session: String, model: String)
    /// A text block of an assistant message of the turn's own, with the message's id.
    case text(String, message: String?)
    /// A message of the turn's own begun (`stream_event` `message_start`, from
    /// `--include-partial-messages`): the words `writing` gives next are its own.
    case writingBegan
    /// The next characters of a text block of the turn's own (`content_block_delta`, `text_delta`).
    case writing(String)
    /// A tool call begun in a message of the turn's own (`content_block_start` of a `tool_use`).
    case toolCallBegan
    /// A thinking block begun or written: that the model thought, and nothing of what.
    case thinking
    /// A thinking block of the turn's own, whole: the summary of what the model thought, within
    /// `ToolStep.thoughtMax` (`--thinking-display summarized`), or nothing for a block that carries
    /// none (`redacted_thinking`, or a launch that asked for none).
    case thought(String)
    /// A tool call of the turn's own, whole: its name and, for a tool that writes a file, the
    /// file; its id, its one-line summary and its input as the work row shows it, within
    /// `ToolStep.inputMax` (`ToolStep`, the phone's rules).
    case toolUse(name: String, path: String?, id: String? = nil, summary: String = "", input: String = "")
    /// One tool's result going back to the model, one for each `tool_result` block of the turn's
    /// own: the call's id, whether it failed, and its text within `ToolStep.resultMax`, with the
    /// size of the whole of it in UTF-8 bytes.
    case toolResult(id: String? = nil, isError: Bool = false, text: String = "", size: Int = 0)
    /// An assistant line Claude Code wrote because the login failed (`error: authentication_failed`).
    case signedOut
    /// An assistant message's usage: context tokens (input and cache together) and output tokens.
    case usage(context: Int, output: Int)
    /// An input of the app's echoed as Claude Code takes it up, by its `uuid`.
    case received(id: String)
    /// A turn's end.
    case result(Result)
    /// The answer to a control request, by its id.
    case controlResponse(id: String)
    /// `system`/`background_tasks_changed`: the agents Claude Code has at work in the background, by
    /// their task's id, and those that started something else in the list (`parent_task_id`), which an
    /// agent waiting on a command of its own is known by, since it is off the list itself meanwhile.
    case background(agents: Set<String>, owners: Set<String> = [])
    /// `system`/`task_notification` of a task that is done for good: one that has handed its report
    /// over, or did not end well. An agent that only waits is `completed` too, with no `handback`.
    case taskOver(String)
    /// Anything else, named by its type.
    case other(String)
    /// A line that is not an event.
    case malformed

    struct Result: Sendable, Equatable {
        var isError: Bool
        var subtype: String
        var text: String?
        var session: String?
        /// The input the result ends (`user_message_uuid`), when Claude Code names it.
        var input: String?
        var errors: [String]
    }
}

enum MindStream {
    /// The model Claude Code names on a message it wrote itself.
    static let synthetic = "<synthetic>"

    /// The tools that write a file, and the key of their input that names it (the phone's
    /// `StreamJSON.fileTools`).
    static let fileTools = ["Write": "file_path", "Edit": "file_path", "MultiEdit": "file_path", "NotebookEdit": "notebook_path"]

    static func events(in line: String) -> [MindEvent] {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return [] }
        guard let object = (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) as? [String: Any],
              let type = object["type"] as? String else { return [.malformed] }
        let subtype = object["subtype"] as? String
        let subagents = object["parent_tool_use_id"] is String
        switch (type, subtype) {
        case ("system", "init"):
            guard let session = object["session_id"] as? String else { return [.malformed] }
            return [.started(session: session, model: object["model"] as? String ?? "")]
        case ("system", "background_tasks_changed"):
            guard let tasks = object["tasks"] as? [Any] else { return [.other("system/background_tasks_changed")] }
            // A workflow is one task, whose agents are not listed.
            let listed = tasks.compactMap { $0 as? [String: Any] }
            return [.background(agents: Set(listed.filter { ["local_agent", "local_workflow"].contains($0["task_type"] as? String) }
                                        .compactMap { $0["task_id"] as? String }),
                                owners: Set(listed.compactMap { $0["parent_task_id"] as? String }))]
        case ("system", "task_notification"):
            guard let id = object["task_id"] as? String,
                  object["handback"] is String || object["status"] as? String != "completed" else {
                return [.other("system/task_notification")]
            }
            return [.taskOver(id)]
        case ("assistant", _):
            guard !subagents, let message = object["message"] as? [String: Any] else { return [.other(type)] }
            if object["error"] as? String == "authentication_failed" { return [.signedOut] }
            var events: [MindEvent] = []
            let replies = object["isApiErrorMessage"] as? Bool != true && message["model"] as? String != synthetic
            if replies, let content = message["content"] as? [Any] {
                for case let block as [String: Any] in content where block["type"] as? String == "text" {
                    if let text = block["text"] as? String, !text.isEmpty {
                        events.append(.text(text, message: message["id"] as? String))
                    }
                }
            }
            for case let block as [String: Any] in message["content"] as? [Any] ?? [] {
                switch block["type"] as? String {
                case "thinking", "redacted_thinking":
                    events.append(.thinking)
                    if replies {
                        events.append(.thought(ToolStep.thought(block) ?? ""))
                    }
                case "tool_use":
                    guard let name = block["name"] as? String else { continue }
                    events.append(.toolUse(name: name, path: fileTools[name].flatMap {
                        (block["input"] as? [String: Any])?[$0] as? String
                    }, id: block["id"] as? String, summary: ToolStep.summary(name: name, input: block["input"]),
                       input: ToolStep.cap(ToolStep.render(input: block["input"]), ToolStep.inputMax).text))
                default:
                    break
                }
            }
            if let usage = message["usage"] as? [String: Any] {
                let context = int(usage["input_tokens"]) + int(usage["cache_creation_input_tokens"])
                    + int(usage["cache_read_input_tokens"])
                events.append(.usage(context: context, output: int(usage["output_tokens"])))
            }
            return events
        case ("stream_event", _):
            // A sub-agent's message is written inside a tool call of the turn's: none of it is the
            // reply's words. The phone's rules (`StreamJSON`).
            guard !subagents, let event = object["event"] as? [String: Any] else { return [.other(type)] }
            switch event["type"] as? String {
            case "message_start":
                return [.writingBegan]
            case "content_block_start":
                switch (event["content_block"] as? [String: Any])?["type"] as? String {
                case "tool_use": return [.toolCallBegan]
                case "thinking", "redacted_thinking": return [.thinking]
                default: return [.other(type)]
                }
            case "content_block_delta":
                guard let delta = event["delta"] as? [String: Any], delta["type"] as? String == "text_delta",
                      let text = delta["text"] as? String, !text.isEmpty else { return [.other(type)] }
                return [.writing(text)]
            default:
                return [.other(type)]
            }
        case ("user", _) where object["isReplay"] as? Bool == true:
            guard let id = object["uuid"] as? String else { return [.other("user/replay")] }
            return [.received(id: id)]
        case ("user", _):
            // A tool's result, in a message of the turn's own: one event a block.
            guard !subagents, let content = (object["message"] as? [String: Any])?["content"] as? [Any] else {
                return [.other(type)]
            }
            let results: [MindEvent] = content.compactMap { item in
                guard let block = item as? [String: Any], block["type"] as? String == "tool_result" else { return nil }
                let text = ToolStep.resultText(block["content"])
                return .toolResult(id: block["tool_use_id"] as? String, isError: (block["is_error"] as? Bool) ?? false,
                                   text: ToolStep.cap(text, ToolStep.resultMax).text, size: text.utf8.count)
            }
            return results.isEmpty ? [.other(type)] : results
        case ("control_response", _):
            guard let response = object["response"] as? [String: Any], let id = response["request_id"] as? String else {
                return [.other(type)]
            }
            return [.controlResponse(id: id)]
        case ("result", _):
            let subtype = subtype ?? ""
            return [.result(.init(isError: (object["is_error"] as? Bool) ?? (subtype != "success"), subtype: subtype,
                                  text: object["result"] as? String, session: object["session_id"] as? String,
                                  input: object["user_message_uuid"] as? String,
                                  errors: (object["errors"] as? [Any])?.compactMap { $0 as? String } ?? []))]
        default:
            return [.other(subtype.map { "\(type)/\($0)" } ?? type)]
        }
    }

    private static func int(_ value: Any?) -> Int { (value as? NSNumber)?.intValue ?? 0 }

    /// The control request a launch writes first; Claude Code answers it once it reads its input.
    static func initialize(id: String) -> String {
        line(["type": "control_request", "request_id": id, "request": ["subtype": "initialize"]])
    }

    /// The input that asks for a turn, under `id`, which the echo and the result carry back.
    static func userTurn(_ text: String, id: String) -> String {
        line(["type": "user", "uuid": id, "message": ["role": "user", "content": text]])
    }

    private static func line(_ object: [String: Any]) -> String {
        let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }
}

/// The words of one reply over the assistant messages of its turn, one message's from the next's
/// parted by a paragraph break: the phone's `ReplyWords`, for the same bytes on both.
struct MindWords: Sendable {
    private var messages: [String] = []
    private var open: String??

    mutating func append(_ text: String, of id: String?) {
        if open != .some(id) {
            messages.append("")
            open = .some(id)
        }
        messages[messages.count - 1] += text
    }

    /// The words of the last message that has any.
    var last: String { messages.last { !$0.allSatisfy(\.isWhitespace) } ?? "" }

    var text: String { messages.filter { !$0.allSatisfy(\.isWhitespace) }.joined(separator: "\n\n") }
}
