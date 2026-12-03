import Foundation

/// One piece of a reply as a hub's mind writes it, for a phone that asked for its turn's reply to
/// be streamed over the nudge's connection (`HubNudge`, `HubMind.nudge`). The reply's words, where
/// its messages and tool calls begin, and each call of the turn's own as the work row's line
/// draws it: the tool's name, its one-line summary (`ToolStep.summary`, never a command), and
/// once it lands whether it succeeded and the size of what came back; and each thought of the
/// turn's own by its id. No call's input or output, no thought's text, and nothing a sub-agent
/// wrote: a call or a thought in full is asked for one at a time (`StepLine`). The log's reply, written under the same nonce, is the truth; this is what the
/// phone draws and reads aloud while it waits for it.
public enum ReplyFrame: Sendable, Equatable {
    /// The mind is answering these person turns, in one reply continuing them all: every frame
    /// after this one, until the next, is that reply's.
    case turn([TurnRef])
    /// A message of the reply begun (`StreamEvent.writingBegan`).
    case message
    /// The next characters of the message's words (`StreamEvent.writing`).
    case text(String)
    /// A tool call begun in the message: its words so far are whole (`StreamEvent.toolCallBegan`).
    case tool
    /// The model is thinking: that it is, and nothing of what. Sent with no id where a thought
    /// begins and again when its block is whole, for Topo's pose alone; then, from a hub that
    /// keeps its steps, with the thought's id, by which its text is asked for (`StepLine`).
    case thinking(id: String? = nil)
    /// A tool call made: the tool's name and, for a tool that writes a file, the file; from a hub
    /// that keeps its steps, the call's id and its summary (at most `ToolStep.summaryMax`
    /// characters). Nothing else of its input.
    case using(name: String, path: String?, id: String? = nil, summary: String? = nil)
    /// A tool's result has gone back to the model: the wait is on the model again. From a hub
    /// that keeps its steps, the call's id, whether it succeeded and the size of what came back,
    /// in UTF-8 bytes.
    case used(id: String? = nil, ok: Bool? = nil, size: Int? = nil)
    /// The mind's answer on the reply ended without one (it threw): its process exited, it
    /// stalled, the turn failed, or the mind stopped or slept under it. What was streamed is no
    /// reply, and goes; the turn may still be answered later, in the log, by a pass that asks it
    /// again, the turn heard again at a wake, or the phone once the lease lapses. A reply the mind
    /// finished and could not save is owed, and comes in the log: no `cut`.
    case cut

    /// The frame as one line of JSON with its newline: a reply's words carry newlines of their own.
    public var line: Data {
        let object: [String: Any] = switch self {
        case .turn(let refs): ["k": "turn", "refs": refs.map(\.description)]
        case .message: ["k": "message"]
        case .text(let text): ["k": "text", "t": text]
        case .tool: ["k": "tool"]
        case .thinking(let id): ["k": "thinking", "i": id].compactMapValues { $0 }
        case .using(let name, let path, let id, let summary):
            ["k": "using", "n": name, "p": path, "i": id, "s": summary.map { String($0.prefix(ToolStep.summaryMax)) }]
                .compactMapValues { $0 }
        case .used(let id, let ok, let size):
            (["k": "used", "i": id, "ok": ok, "z": size] as [String: Any?]).compactMapValues { $0 }
        case .cut: ["k": "cut"]
        }
        var data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        data.append(UInt8(ascii: "\n"))
        return data
    }

    /// The frame as lines of no more than `maximum` bytes each, newline included: words whose line
    /// would be longer go as several `text` frames, split between characters, which run together
    /// into the same words. A single character whose line is longer still goes whole.
    public func lines(within maximum: Int) -> [Data] {
        let whole = line
        guard whole.count > maximum, case .text(let text) = self, text.count > 1 else { return [whole] }
        let half = text.index(text.startIndex, offsetBy: text.count / 2)
        return ReplyFrame.text(String(text[..<half])).lines(within: maximum)
            + ReplyFrame.text(String(text[half...])).lines(within: maximum)
    }

    /// The frame a line holds, or nil for a line that is not one.
    public init?(line: String) {
        guard line.hasPrefix("{"),
              let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
              let kind = object["k"] as? String else { return nil }
        switch kind {
        case "turn":
            guard let refs = (object["refs"] as? [String])?.compactMap(TurnRef.init(parsing:)), !refs.isEmpty else { return nil }
            self = .turn(refs)
        case "message": self = .message
        case "text":
            guard let text = object["t"] as? String else { return nil }
            self = .text(text)
        case "tool": self = .tool
        case "thinking": self = .thinking(id: Self.id(object["i"]))
        case "using":
            guard let name = object["n"] as? String else { return nil }
            self = .using(name: name, path: object["p"] as? String, id: Self.id(object["i"]),
                          summary: (object["s"] as? String).map { String($0.prefix(ToolStep.summaryMax)) })
        case "used":
            let ok = (object["ok"] as? NSNumber).flatMap { CFGetTypeID($0) == CFBooleanGetTypeID() ? $0.boolValue : nil }
            let size = (object["z"] as? NSNumber).flatMap { CFGetTypeID($0) == CFBooleanGetTypeID() ? nil : $0.intValue }
            self = .used(id: Self.id(object["i"]), ok: ok, size: size.map { max(0, $0) })
        case "cut": self = .cut
        default: return nil
        }
    }

    /// A call's id as a frame or a `step` request may carry it: 1 to `StepLine.idMaximum`
    /// letters, digits, `_` or `-` (Claude Code's are `toolu_` and letters and digits), or none.
    static func id(_ value: Any?) -> String? {
        guard let id = value as? String, StepLine.isID(id) else { return nil }
        return id
    }
}

/// A hub's answer to a phone's `step` request for one tool call of a reply it streamed
/// (`docs/hub.md`, *A step in full*), kept in the hub's memory: one line of JSON each, `in`
/// and `out` with the next characters of the call's input and of what came back, in that order,
/// then `end` with whether the call succeeded. The input as `ToolStep.render` writes it and the
/// result as Claude Code returned it, each within `ToolStep`'s caps. A thought's answer is its
/// text as `in`, an empty `out`, and an `end` that succeeded.
public enum StepLine: Sendable, Equatable {
    case input(String)
    case output(String)
    /// The answer's end, with whether the call succeeded; nil when it has no result yet (still
    /// running, or cut off before one came).
    case end(ok: Bool?)
    /// A line of a kind this build does not know, which a reader passes over.
    case other(String)

    /// The longest id a call may have.
    public static let idMaximum = 64

    public static func isID<S: StringProtocol>(_ id: S) -> Bool {
        (1...idMaximum).contains(id.count)
            && id.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "_" || $0 == "-") }
    }

    public var line: Data {
        let object: [String: Any] = switch self {
        case .input(let text): ["k": "in", "t": text]
        case .output(let text): ["k": "out", "t": text]
        case .end(let ok?): ["k": "end", "ok": ok]
        case .end(nil): ["k": "end"]
        case .other(let kind): ["k": kind]
        }
        var data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        data.append(UInt8(ascii: "\n"))
        return data
    }

    public init?(line: String) {
        guard line.hasPrefix("{"),
              let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
              let kind = object["k"] as? String else { return nil }
        switch kind {
        case "in": guard let text = object["t"] as? String else { return nil }; self = .input(text)
        case "out": guard let text = object["t"] as? String else { return nil }; self = .output(text)
        // An `ok` that is absent, or no boolean, is no result yet.
        case "end": self = .end(ok: (object["ok"] as? NSNumber).flatMap { CFGetTypeID($0) == CFBooleanGetTypeID() ? $0.boolValue : nil })
        default: self = .other(kind)
        }
    }

    /// A step's whole answer as lines of no more than `maximum` bytes each, newline included: a
    /// part whose line would be longer goes as several, split between characters, which run
    /// together into the same text.
    public static func lines(for step: StepContent, within maximum: Int) -> [Data] {
        func split(_ make: (String) -> StepLine, _ text: String) -> [Data] {
            let whole = make(text).line
            guard whole.count > maximum, text.count > 1 else { return [whole] }
            let half = text.index(text.startIndex, offsetBy: text.count / 2)
            return split(make, String(text[..<half])) + split(make, String(text[half...]))
        }
        return split(StepLine.input, step.input) + split(StepLine.output, step.output) + [StepLine.end(ok: step.ok).line]
    }
}

/// One tool call of a reply in full, as a hub keeps it and a phone asks for it; or one thought,
/// its text as `input`, nothing as `output`, and `ok` true.
public struct StepContent: Sendable, Equatable {
    public var input: String
    public var output: String
    /// Whether the call succeeded; nil while it has no result (running, or cut off before one).
    public var ok: Bool?

    public init(input: String, output: String = "", ok: Bool? = nil) {
        self.input = input
        self.output = output
        self.ok = ok
    }

    /// What it holds, in characters, for a budget.
    public var size: Int { input.count + output.count }

    /// Reads the lines of an answer in order: nil while it goes on, the step at its `end`.
    /// A line out of order (an `in` after an `out`) is refused, and so is anything after the end;
    /// a line of a kind it does not know is passed over.
    public struct Reading: Sendable {
        private var input = "", output = "", outputBegun = false, ended = false
        public init() {}

        public enum Next: Sendable, Equatable { case more, done(StepContent), refused }

        public mutating func take(_ line: StepLine) -> Next {
            guard !ended else { return .refused }
            switch line {
            case .input(let text):
                guard !outputBegun else { return .refused }
                input += text
                return .more
            case .output(let text):
                outputBegun = true
                output += text
                return .more
            case .end(let ok):
                ended = true
                return .done(StepContent(input: input, output: output, ok: ok))
            case .other:
                return .more
            }
        }
    }
}
