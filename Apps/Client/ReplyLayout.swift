import Foundation

/// A reply's words cut where its steps happened: the steps taken before any word (`lead`), drawn
/// under the person's turn, and the reply's parts, each followed by the steps taken once its words
/// were written. A step says where it happened by how much of the reply had been written when it
/// began (`WorkStep.at`); the reply is cut there at the paragraph break `ReplyWords` put between
/// one message's words and the next's, which is where a tool call falls, so a cut never lands
/// inside a paragraph. A break inside a code fence is no cut: a step whose break is one is drawn at
/// the break before the fence. A step at or past the end of the words is drawn after them, which
/// is where the live reply's newest steps stand while it is written.
///
/// A reply with no steps past its first word is one part, drawn whole as it always was.
struct ReplyLayout: Equatable {
    struct Part: Equatable {
        let text: String
        /// The steps taken once `text` was written, drawn under it.
        let steps: [WorkStep]
    }

    let lead: [WorkStep]
    let parts: [Part]

    /// Whether anything is drawn between or after the words: a reply laid out as more than its words.
    var cut: Bool { parts.contains { !$0.steps.isEmpty } }

    static func of(_ text: String, steps: [WorkStep]) -> ReplyLayout {
        let chars = Array(text)
        let breaks = Self.breaks(chars)
        var lead: [WorkStep] = []
        // The steps at each cut, by where in the words the cut is; the end of the words is `chars.count`.
        var at: [Int: [WorkStep]] = [:]
        for step in steps {
            guard step.at > 0 else { lead.append(step); continue }
            if step.at >= chars.count {
                at[chars.count, default: []].append(step)
            } else if let cut = breaks.last(where: { $0 <= step.at }) {
                at[cut, default: []].append(step)
            } else {
                lead.append(step)
            }
        }
        var parts: [Part] = []
        var start = 0
        for key in at.keys.sorted() {
            // A cut never stands before where the last one left off: the newlines after a cut
            // are skipped, and `breaks` names a run of them once.
            let cut = max(key, start)
            let words = String(chars[start..<cut]).trimmingCharacters(in: .newlines)
            if words.isEmpty, let last = parts.popLast() {
                // Nothing written between two cuts: their steps are one run.
                parts.append(Part(text: last.text, steps: last.steps + (at[key] ?? [])))
            } else if words.isEmpty {
                lead += at[key] ?? []
            } else {
                parts.append(Part(text: words, steps: at[key] ?? []))
            }
            start = cut
            while start < chars.count, chars[start].isNewline { start += 1 }
        }
        let rest = start < chars.count ? String(chars[start...]).trimmingCharacters(in: .newlines) : ""
        if !rest.isEmpty || parts.isEmpty { parts.append(Part(text: parts.isEmpty ? text : rest, steps: [])) }
        return ReplyLayout(lead: lead, parts: parts)
    }

    /// Every place a paragraph break stands in `chars` outside a code fence: the first newline of
    /// each run of two or more, so a step is cut at the last of them at or before it, and a step
    /// inside a run of three or more newlines is cut where the run begins.
    static func breaks(_ chars: [Character]) -> [Int] {
        var breaks: [Int] = []
        var fence: String?
        var lineStart = 0
        for i in chars.indices where chars[i].isNewline {
            let line = String(chars[lineStart..<i]).drop { $0 == " " }
            if let open = fence {
                if line.hasPrefix(open), line.drop(while: { $0 == open.first }).allSatisfy(\.isWhitespace) { fence = nil }
            } else if let marker = Self.fence(line) {
                fence = marker
            }
            if fence == nil, i + 1 < chars.count, chars[i + 1].isNewline, i == 0 || !chars[i - 1].isNewline { breaks.append(i) }
            lineStart = i + 1
        }
        return breaks
    }

    /// The fence a line opens, three or more backticks or tildes, or nil.
    private static func fence(_ line: Substring) -> String? {
        for mark in ["`", "~"] {
            let run = line.prefix { String($0) == mark }
            if run.count >= 3 { return String(run) }
        }
        return nil
    }
}
