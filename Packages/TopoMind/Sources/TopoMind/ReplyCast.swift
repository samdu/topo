import Foundation
import TopoCore

/// The reply the mind is writing now, handed as it is written to the phones that nudged for the
/// turn it answers (`HubMind.nudge`), each over its own connection (`ReplyFrame`).
///
/// One turn at a time, as the mind answers: `begin` names the person turns the reply answers,
/// `write` hands each piece the brain reads off Claude Code's stream once the turn is its own
/// (after its input's echo), and `end` closes it. A follower names the turn it is for by its mark
/// (the eight letters or digits of the turn's nonce the phone's marks carry) and is handed only a
/// reply that answers that turn: `.turn` with the refs it answers first, then its frames. One that
/// comes while that reply is being written is handed what it has missed first, in one frame of
/// words per message, so it draws the same text. Everything is handed under one lock, in the order
/// it was written, and synchronously: a follower's hand sends and does not wait, so nothing here
/// waits on a phone.
///
/// Each tool call of a reply in full, its input and what came back, and each thought's text
/// (`keep`), is kept here and nowhere else, under the marks of the reply it was made in, for a phone that asks for it by
/// the call's id (`step`): past the reply's end, for the last `keepReplies` replies and no more
/// than `budget` characters across them, the oldest going first and never the reply being
/// written, which is held to the budget on its own: a call that would take it past is not kept,
/// nor one whose result would, so the phone hears the Mac no longer has it. A call with no result
/// yet (running, or cut off before one) is kept with no outcome. All of it is gone when the mind
/// stops (`forget`). Each reply's size is counted as it grows, so fitting is a count, not a walk. In memory alone: a command or what
/// it printed can hold a connection's token.
public final class ReplyCast: @unchecked Sendable {
    public typealias Hand = @Sendable (ReplyFrame) -> Void

    private let lock = NSLock()
    /// The reply being written: the marks of the turns it answers, the frame that names them, and
    /// its frames so far, words of one message run together.
    private var current: (marks: Set<String>, turn: ReplyFrame, frames: [ReplyFrame], handedWords: Bool)?
    private var followers: [UUID: (mark: String, hand: Hand)] = [:]

    /// A tool call of the reply being written, in full, or a thought's text (`NativeBrain.keeps`).
    public enum Kept: Sendable, Equatable {
        case call(id: String, input: String)
        case result(id: String, ok: Bool, text: String)
        /// A thought, whole: kept as a step whose input is its text, and done.
        case thought(id: String, text: String)
    }

    public static let keepReplies = 40
    public static let budget = 4_000_000

    /// The calls of each reply, newest last, by their id, with the marks of the turns it answers.
    private var kept: [(marks: Set<String>, steps: [String: StepContent], size: Int)] = []
    /// The characters of every call kept, the sum of `kept`'s sizes.
    private var keptSize = 0
    /// Whether the newest of `kept` is the reply being written.
    private var keeping = false

    public init() {}

    /// The mind is asked to answer `answering`: what is written from here is that reply's.
    func begin(_ answering: [Turn]) {
        lock.withLock {
            let marks = Set(answering.map { HubMind.mark(of: $0.nonce) })
            let turn = ReplyFrame.turn(answering.map(\.ref))
            current = (marks, turn, [], false)
            kept.append((marks, [:], 0))
            keeping = true
            fit()
            for follower in followers.values where marks.contains(follower.mark) { follower.hand(turn) }
        }
    }

    /// A piece of the reply being written. Nothing outside a `begin` and its `end`.
    func write(_ frame: ReplyFrame) {
        lock.withLock {
            guard var reply = current else { return }
            if case .text(let more) = frame, case .text(let had)? = reply.frames.last {
                reply.frames[reply.frames.count - 1] = .text(had + more)
            } else {
                reply.frames.append(frame)
            }
            let following = followers.values.filter { reply.marks.contains($0.mark) }
            if case .text = frame, !reply.handedWords, !following.isEmpty {
                reply.handedWords = true
                Perf.mark("hub.stream.first followers=\(following.count)")
            }
            current = reply
            for follower in following { follower.hand(frame) }
        }
    }

    /// The mind's turn on the reply being written ended with no reply to come from it (the
    /// brain's answer threw): its followers are handed `.cut`.
    func cut() {
        lock.withLock {
            guard let reply = current else { return }
            for follower in followers.values where reply.marks.contains(follower.mark) { follower.hand(.cut) }
        }
    }

    /// The reply's turn is over, answered or not.
    func end() {
        lock.withLock {
            current = nil
            keeping = false
            fit()
        }
    }

    /// A call of the reply being written, or its result, kept for a phone that asks for it.
    /// Nothing outside a `begin` and its `end`; a result for a call not kept is none.
    func keep(_ part: Kept) {
        lock.withLock {
            guard keeping, var reply = kept.last else { return }
            let before = reply.size
            switch part {
            case .call(let id, let input), .thought(let id, let input):
                var step = StepContent(input: input)
                if case .thought = part { step.ok = true }
                let had = reply.steps[id]?.size ?? 0
                guard reply.size - had + step.size <= Self.budget else { return }
                reply.steps[id] = step
                reply.size += step.size - had
            case .result(let id, let ok, let text):
                guard var step = reply.steps[id] else { return }
                let had = step.size
                step.output = text
                step.ok = ok
                if reply.size - had + step.size > Self.budget {
                    reply.steps[id] = nil
                    reply.size -= had
                } else {
                    reply.steps[id] = step
                    reply.size += step.size - had
                }
            }
            kept[kept.count - 1] = reply
            keptSize += reply.size - before
            fit()
        }
    }

    /// The call `id` of a reply that answers the turn `mark` names, as kept; nil for one of any
    /// other reply, or one let go.
    public func step(_ mark: String, _ id: String) -> StepContent? {
        let mark = mark.lowercased()
        return lock.withLock {
            kept.last { $0.marks.contains(mark) && $0.steps[id] != nil }?.steps[id]
        }
    }

    /// Every call kept, when the mind stops.
    func forget() {
        lock.withLock {
            kept = []
            keptSize = 0
            keeping = false
        }
    }

    /// The oldest replies let go past `keepReplies` and `budget`; the reply being written is
    /// never let go.
    private func fit() {
        let floor = keeping ? 1 : 0
        while kept.count > floor, kept.count > Self.keepReplies || keptSize > Self.budget {
            keptSize -= kept.removeFirst().size
        }
    }

    /// Hands `hand` the reply to the turn `mark` names, from what has been written of it already
    /// if it is being written now, until `stop` with the id returned.
    func follow(_ mark: String, _ hand: @escaping Hand) -> UUID {
        let id = UUID()
        let mark = mark.lowercased()
        lock.withLock {
            if let reply = current, reply.marks.contains(mark) {
                hand(reply.turn)
                reply.frames.forEach(hand)
            }
            followers[id] = (mark, hand)
        }
        return id
    }

    func stop(_ id: UUID) {
        lock.withLock { followers[id] = nil }
    }

    /// `hand`, while `on` says so: from the first frame handed with `on` false, nothing more of
    /// the reply is handed but `.cut`, which carries no words, so a reply stopped mid-stream is
    /// not resumed with a gap in it. For the hub's "Stream replies to the phone", which turned off
    /// stops a stream in progress.
    public static func gated(_ hand: @escaping Hand, while on: @escaping @Sendable () -> Bool) -> Hand {
        let stopped = Latch()
        return { frame in
            if frame != .cut, stopped.trip(if: !on()) { return }
            hand(frame)
        }
    }

    private final class Latch: @unchecked Sendable {
        private let lock = NSLock()
        private var tripped = false
        /// True from the first call whose `condition` is true.
        func trip(if condition: Bool) -> Bool { lock.withLock { if condition { tripped = true }; return tripped } }
    }

    /// How many follow now, for the suites.
    var following: Int { lock.withLock { followers.count } }
}
