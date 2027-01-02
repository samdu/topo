import Foundation
import TopoCore

/// Which turns of the log the mind's conversation has been told, kept per device as runs of
/// sequence numbers: the phone's `Coverage`, so a branch that arrives late is still found unseen.
struct MindCoverage: Codable, Equatable, Sendable {
    private(set) var runs: [String: [ClosedRange<Int64>]] = [:]

    init() {}
    init(runs: [String: [ClosedRange<Int64>]]) { self.runs = runs }
    init(_ refs: some Sequence<TurnRef>) { insert(refs) }

    func contains(_ ref: TurnRef) -> Bool {
        runs[ref.device.rawValue]?.contains { $0.contains(ref.sequence) } ?? false
    }

    /// The first of a device's turns, up to `newest`, that is not here; nil when all are.
    func firstMissing(of device: DeviceID, upTo newest: Int64) -> Int64? {
        let first = runs[device.rawValue]?.first { $0.contains(1) }.map { $0.upperBound + 1 } ?? 1
        return first <= newest ? first : nil
    }

    /// Every turn of each device up to a sequence number (`Transcript.before`).
    mutating func insert(upTo before: [DeviceID: Int64]) {
        insert(before.flatMap { device, last in
            last < 1 ? [] : (1...last).map { TurnRef(device: device, sequence: $0) }
        })
    }

    var count: Int { runs.values.reduce(0) { $0 + $1.reduce(0) { $0 + Int($1.count) } } }

    mutating func insert(_ refs: some Sequence<TurnRef>) {
        var added: [String: [Int64]] = [:]
        for ref in refs { added[ref.device.rawValue, default: []].append(ref.sequence) }
        for (device, sequences) in added {
            let all = Set((runs[device] ?? []).flatMap { Array($0) } + sequences).sorted()
            var out: [ClosedRange<Int64>] = []
            for value in all {
                if let last = out.last, last.upperBound + 1 == value { out[out.count - 1] = last.lowerBound...value }
                else { out.append(value...value) }
            }
            runs[device] = out
        }
    }

    mutating func formUnion(_ other: MindCoverage) {
        for (device, ranges) in other.runs {
            insert(ranges.flatMap { $0.map { TurnRef(device: DeviceID(device), sequence: $0) } })
        }
    }
}

/// The mind's record on disk: the session its conversation is, what of the log that conversation
/// has been told, and the one input outstanding, recorded before it is sent.
struct MindLedger: Codable, Equatable, Sendable {
    var session: String?
    var seen = MindCoverage()
    var pending: Pending?
    /// The files brought into the mind's home for turns (`MindAttachments`), by the turn's nonce;
    /// optional, so a ledger written before there were any still reads.
    var files: [String: File]?
    /// What the mind said with nobody waiting for it that the log does not hold yet, oldest first.
    var unasked: [MindOwnTurns.Said]?
    /// The conversation left for one another device sent (`NativeBrain.takeUp`), kept until that one
    /// has answered: gone back to when its first turn here ends any other way.
    var previous: Previous?
    /// The id another device's conversation was placed here under, while it is one of these.
    var placed: String?

    struct Previous: Codable, Equatable, Sendable {
        var session: String?
        var seen: MindCoverage
        /// It was another device's too: nothing but this names its file.
        var placed: String?
    }

    /// The conversation another device sent has answered, so it is this mind's. Returns the id of one
    /// no record names any more.
    mutating func settle() -> String? {
        guard let left = previous, pending?.state == .answered else { return nil }
        previous = nil
        return left.placed
    }

    /// One file placed in the mind's home from its record (`TurnAttachment`).
    struct File: Codable, Equatable, Sendable {
        /// The turn whose words name it.
        var ref: TurnRef
        var name: String
        /// The copy placed, which the home's file is taken for only while it still is.
        var copy: MindAttachments.Copy
        /// Its record is removed: the copy in the home is the only one.
        var released = false
        /// An input that named the copy's path has been counted to the conversation under a
        /// session the ledger knew: taken up, and answered in the log or moved past by it. Only
        /// then is its record let go. Nil is not yet.
        var told: Bool?
    }

    struct Pending: Codable, Equatable, Sendable {
        enum State: String, Codable, Sendable {
            /// Written to the process, not yet echoed back: whether it was taken up is not known.
            case sent
            /// Echoed: the conversation has it.
            case received
            /// Answered; `text` is the reply, still to be in the log.
            case answered
            /// Received and ended with no answer (an error result, the process gone mid-turn):
            /// not asked again by itself.
            case unresolved
        }
        var input: String
        var nonce: String
        var parents: [TurnRef]
        var answering: [TurnRef]
        /// Every turn the input told, or for a fresh conversation counted as its history.
        var covers: MindCoverage
        var session: String?
        var sentAt: Date
        var state: State
        var text: String?
        /// The nonces of the files whose paths in the mind's home the input named.
        var files: [String]?
    }

    /// `pending` counted to the conversation: what it covers is seen (a session it began replacing
    /// the one before, and what that saw), and the files whose paths it named are told when the
    /// conversation it went to is known (`session`).
    mutating func count(_ pending: Pending) {
        if let session = pending.session, session != self.session {
            self.session = session
            seen = pending.covers
        } else {
            seen.formUnion(pending.covers)
        }
        // With no session the next input starts a conversation that never had it.
        guard pending.session != nil else { return }
        for nonce in pending.files ?? [] { files?[nonce]?.told = true }
    }

    /// No file is an empty ledger. A file that cannot be read or decoded throws and is never taken
    /// for an empty one.
    static func load(_ url: URL) throws -> MindLedger {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return MindLedger()
        }
        return try JSONDecoder().decode(MindLedger.self, from: data)
    }

    func save(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}
