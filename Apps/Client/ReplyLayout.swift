import Foundation

/// A reply's words cut where its steps happened: the steps taken before any word (`lead`), drawn
/// under the person's turn, and the reply's parts, each followed by the steps taken once its words
/// were written. A step says where it happened by how much of the reply had been written when it
/// began (`WorkStep.at`); the reply is cut at the last break between two of its top-level Markdown
/// blocks at or before that (`breaks`), and `ReplyWords` puts one between one message's words and
/// the next's, which is where a tool call falls. A cut never lands inside a paragraph, a code
/// block, a list or a quote: a step inside one is drawn at the break before it. A step at or past
/// the end of the words is drawn after them, which is where the live reply's newest steps stand
/// while it is written.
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
        let breaks = Self.breaks(text, chars)
        var lead: [WorkStep] = []
        // The steps at each cut, by where in the words the cut is; the end of the words is `chars.count`.
        var at: [Int: [WorkStep]] = [:]
        for step in steps {
            guard step.at > 0 else { lead.append(step); continue }
            if step.at >= chars.count {
                at[chars.count, default: []].append(step)
            } else if let cut = breaks.last(where: { $0.cut <= step.at }) {
                at[cut.cut, default: []].append(step)
            } else {
                lead.append(step)
            }
        }
        // Where the words after each cut begin: the first line of the next block.
        let resumes = Dictionary(breaks.map { ($0.cut, $0.next) }, uniquingKeysWith: { first, _ in first })
        var parts: [Part] = []
        var start = 0
        for key in at.keys.sorted() {
            // A cut never stands before where the last one left off.
            let cut = max(key, start)
            let words = Self.trimmed(chars[start..<cut])
            if words.isEmpty, let last = parts.popLast() {
                // Nothing written between two cuts: their steps are one run.
                parts.append(Part(text: last.text, steps: last.steps + (at[key] ?? [])))
            } else if words.isEmpty {
                lead += at[key] ?? []
            } else {
                parts.append(Part(text: words, steps: at[key] ?? []))
            }
            start = max(cut, resumes[key] ?? cut)
        }
        let rest = start < chars.count ? Self.trimmed(chars[start...]) : ""
        if !rest.isEmpty || parts.isEmpty { parts.append(Part(text: parts.isEmpty ? text : rest, steps: [])) }
        return ReplyLayout(lead: lead, parts: parts)
    }

    /// A part's words without the blank lines round them; a line's own indent stays, since it
    /// can make the line code.
    private static func trimmed(_ chars: ArraySlice<Character>) -> String {
        var lines = String(chars).split(omittingEmptySubsequences: false, whereSeparator: Self.endsLine)
        while let first = lines.first, first.allSatisfy(\.isWhitespace) { lines.removeFirst() }
        while let last = lines.last, last.allSatisfy(\.isWhitespace) { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    /// Whether a character ends a line as CommonMark counts them: a line feed, a carriage return,
    /// or the two together, which Swift holds as one character.
    private static func endsLine(_ c: Character) -> Bool {
        c == "\n" || c == "\r" || c == "\r\n"
    }

    /// A place the reply can be cut: the newline ending one top-level block of its Markdown
    /// (`cut`), and the start of the line the next one begins on (`next`).
    struct Break: Equatable {
        let cut: Int
        let next: Int
    }

    /// Every place between two top-level blocks of the reply, as the transcript's own parse reads
    /// it (`Markdown.parse`): a code block, fenced or indented, a list and a quote are each one
    /// block, so no cut lands inside one, and a blank line of spaces is a break like an empty one.
    /// A reply the parse refuses has none, and is drawn whole.
    static func breaks(_ text: String, _ chars: [Character]) -> [Break] {
        if let kept = cache.object(forKey: text as NSString) { return kept.breaks }
        let breaks = Self.reading(text, chars)
        cache.setObject(Kept(breaks), forKey: text as NSString)
        return breaks
    }

    private static func reading(_ text: String, _ chars: [Character]) -> [Break] {
        guard let parsed = try? Markdown.parse(text) else { return [] }
        // Each top-level block's first and last line, by its identity, or by its first line for
        // HTML, which carries no block intent.
        var spans: [Int: (first: Int, last: Int)] = [:]
        // The runs of one HTML block share the first line of the first of them.
        var html: Int?
        for run in parsed.runs {
            guard let place = run.markdownSourcePosition else { continue }
            let outer = run.presentationIntent?.components.last?.identity
            html = outer == nil ? (html ?? -place.startLine) : nil
            guard let key = outer ?? html else { continue }
            let span = spans[key] ?? (place.startLine, place.endLine)
            spans[key] = (min(span.first, place.startLine), max(span.last, place.endLine))
        }
        // Where each line begins and ends in `chars`, 1-based as the parse counts them.
        var starts = [0, 0]
        var ends = [0]
        for i in chars.indices where Self.endsLine(chars[i]) {
            ends.append(i)
            starts.append(i + 1)
        }
        ends.append(chars.count)
        let blocks = spans.values.sorted { $0.first < $1.first }
        var breaks: [Break] = []
        for (one, next) in zip(blocks, blocks.dropFirst()) where one.last < next.first {
            guard ends.indices.contains(one.last), starts.indices.contains(next.first) else { continue }
            breaks.append(Break(cut: ends[one.last], next: starts[next.first]))
        }
        return breaks
    }

    private final class Kept: @unchecked Sendable {
        let breaks: [Break]
        init(_ breaks: [Break]) { self.breaks = breaks }
    }

    nonisolated(unsafe) private static let cache: NSCache<NSString, Kept> = {
        let cache = NSCache<NSString, Kept>()
        cache.countLimit = 200
        return cache
    }()
}
