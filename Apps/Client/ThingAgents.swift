#if os(iOS)
import Foundation
import TopoCore

/// The agents that worked on the person's Things, in the guest's home: their transcripts are
/// kept in each Thing's folder from here, and put back here for one to be gone on with
/// (`docs/things.md`).
///
/// Claude Code keeps an agent at `.claude/projects/<folder>/<session>/subagents/agent-<id>.jsonl`,
/// with `agent-<id>.meta.json` beside it, and `SendMessage` finds it by its id in the session
/// that asks. That is its layout as it is, and not one it documents.
///
/// The home is the guest's to write in, so all of it is reached with no link followed (`HomeFile`).
struct ThingAgents: Sendable {
    /// The guest's home, as the app sees it.
    let home: URL
    /// Every key and token the app holds and each value the guest was answered, hidden in what is kept as
    /// it is and as an address, a JSON string or base64 writes it.
    /// Nil when they cannot be read, and then nothing is kept.
    let secrets: @Sendable () async -> [String]?
    /// How long a transcript lies unchanged before it is kept while its agent has not said it is
    /// done: one cut off with its process never does.
    static let quiet: TimeInterval = 60

    struct Working: Equatable, Sendable {
        var agent: ThingAgent
        /// The folder it is in, down from the home.
        var folder: [String]
        var isDone: Bool
    }

    /// Every agent of a Thing in the guest's home, the newest copy of one that is in two sessions.
    func working() -> [Working] {
        var found: [String: Working] = [:]
        for session in folders(in: Self.projects).flatMap(folders(in:)) {
            let folder = session + ["subagents"]
            for (id, about) in Self.said(in: folder, under: home) {
                guard let facts = HomeFile.facts(named: ThingAgent.transcript(id), in: folder, under: home),
                      let agent = ThingAgent(id: id, about: about, changed: facts.changed, bytes: facts.bytes) else { continue }
                if let other = found[id], other.agent.changed >= agent.changed { continue }
                let isDone = ((try? JSONSerialization.jsonObject(with: Data(about.utf8))) as? [String: Any])?["finished"] as? Bool ?? false
                found[id] = Working(agent: agent, folder: folder, isDone: isDone)
            }
        }
        return found.values.sorted { $0.agent.id < $1.agent.id }
    }

    /// Keeps in each Thing's folder what its agents have written since it was last kept, answering
    /// what could not be.
    @discardableResult
    func keep(for things: Set<String>, in mirror: VaultMirror, now: Date) async -> [String] {
        var kept: [String: [ThingAgent]] = [:], refused: [String] = []
        for one in working() where things.contains(one.agent.slug) && (one.isDone || now.timeIntervalSince(one.agent.changed) >= Self.quiet) {
            guard !Task.isCancelled else { break }
            let slug = one.agent.slug
            do {
                if kept[slug] == nil { kept[slug] = try await mirror.agents(of: slug) }
                if let old = kept[slug]?.first(where: { $0.id == one.agent.id }), old.changed >= one.agent.changed { continue }
                // The transcript first, so a value answered meanwhile is not in it and unknown.
                let read = HomeFile.read(named: ThingAgent.transcript(one.agent.id), in: one.folder, under: home)
                guard let secrets = await secrets() else { return refused + ["the keys to leave out cannot be read"] }
                // A sign-out takes the transcripts away before it forgets what was answered or given, so with
                // this one there still, those were read whole. The connections' tokens go first, by when the
                // pass this is in has been cancelled, which `VaultMirror.keep` looks at.
                guard HomeFile.facts(named: ThingAgent.transcript(one.agent.id), in: one.folder, under: home) != nil else { continue }
                let hide = Self.hiding(secrets)
                guard let transcript = read, let agent = one.agent.withoutSecrets(hide: hide),
                      try await mirror.keep(agent, transcript: ThingAgent.withoutSecrets(transcript, hide: hide)) else {
                    refused.append(one.agent.id)
                    continue
                }
            } catch {
                refused.append("\(one.agent.id): \(error)")
            }
        }
        return refused
    }

    /// Hides each of `secrets` wherever it is, and then every credential of a known form. A shell takes
    /// the line's end off one, so it is looked for without; and one of several lines is hidden by each
    /// long one too, which is how a file it is part of has it, but for a file too long to be keys.
    static func hiding(_ secrets: [String]) -> @Sendable (String) -> String {
        // One too short to be a key would take words with it.
        let secrets = Set(secrets.flatMap { secret in
            let lines = secret.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            return [secret, secret.trimmingCharacters(in: .whitespacesAndNewlines)]
                + (lines.count > 200 ? [] : lines.filter { $0.count >= 16 && Set($0).count >= 5 })
        }.filter { $0.count >= 6 })
        // An address can write a space as a plus, and a letter with its accent apart is the same letter.
        let written = Set(secrets.flatMap { [$0, $0.precomposedStringWithCanonicalMapping, $0.decomposedStringWithCanonicalMapping] }
            .flatMap { [$0, $0.replacingOccurrences(of: " ", with: "+")] }.map { Array($0.utf8) })
        let encoded = Set(secrets.flatMap(encodings))
        return { text in GuestResident.redacted(without(written, encoded: encoded, in: text)) }
    }

    /// What base64 makes of `secret` whatever it is encoded with: the letters that are its alone, at each
    /// of the three places in a group of three bytes it can begin, in the alphabet of an address too.
    static func encodings(of secret: String) -> [[UInt8]] {
        let bytes = Data(secret.utf8)
        return (0..<3).flatMap { before -> [[UInt8]] in
            let letters = Array((Data(count: before) + bytes).base64EncodedString().utf8)
            let own = String(decoding: letters[((before * 8 + 5) / 6)..<((before + bytes.count) * 8 / 6)], as: UTF8.self)
            return Set([own, own.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")]).map { Array($0.utf8) }
        }
    }

    /// Some text as it reads once what wrote it is undone, and where in the text each of its bytes is
    /// written. What is found in it is found however each letter was written, and not by guessing at how.
    private struct Reading {
        var bytes: [UInt8] = []
        /// One more than there are bytes: the last is the text's end.
        var places: [Int] = []

        init(_ text: String) {
            bytes = Array(text.utf8)
            places = Array(0...bytes.count)
        }

        /// `other` with each of what `undo` finds in place of what it was written as. Nil when it finds none.
        private init?(_ other: Reading, _ mark: UInt8, undo: (ArraySlice<UInt8>) -> (bytes: [UInt8], length: Int)?) {
            guard other.bytes.contains(mark) else { return nil }
            bytes.reserveCapacity(other.bytes.count)
            places.reserveCapacity(other.places.count)
            var at = 0, found = false
            while at < other.bytes.count {
                if other.bytes[at] == mark, let one = undo(other.bytes[at...]) {
                    bytes += one.bytes
                    places += one.bytes.map { _ in other.places[at] }
                    at += one.length
                    found = true
                } else {
                    bytes.append(other.bytes[at])
                    places.append(other.places[at])
                    at += 1
                }
            }
            guard found else { return nil }
            places.append(other.places[at])
        }

        /// With each `%2F` of an address read, in either case.
        var fromAddress: Reading? {
            Reading(self, UInt8(ascii: "%")) { rest in Self.number(rest.dropFirst(), digits: 2).map { ([UInt8($0)], 3) } }
        }

        /// With each escape of a JSON string read.
        var fromString: Reading? {
            Reading(self, UInt8(ascii: "\\")) { rest in
                guard let letter = rest.dropFirst().first else { return nil }
                switch letter {
                case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): return ([letter], 2)
                case UInt8(ascii: "n"): return ([0x0A], 2)
                case UInt8(ascii: "t"): return ([0x09], 2)
                case UInt8(ascii: "r"): return ([0x0D], 2)
                case UInt8(ascii: "b"): return ([0x08], 2)
                case UInt8(ascii: "f"): return ([0x0C], 2)
                case UInt8(ascii: "u"):
                    guard let unit = Self.number(rest.dropFirst(2), digits: 4) else { return nil }
                    if let scalar = Unicode.Scalar(unit) { return (Array(String(scalar).utf8), 6) }
                    // Two together are one letter.
                    let second = rest.dropFirst(6)
                    guard second.starts(with: Array("\\u".utf8)), let low = Self.number(second.dropFirst(2), digits: 4),
                          (0xD800..<0xDC00).contains(unit), (0xDC00..<0xE000).contains(low),
                          let scalar = Unicode.Scalar(0x10000 + (unit - 0xD800) << 10 + (low - 0xDC00)) else { return nil }
                    return (Array(String(scalar).utf8), 12)
                default: return nil
                }
            }
        }

        private static func number(_ bytes: ArraySlice<UInt8>, digits: Int) -> UInt32? {
            let bytes = bytes.prefix(digits)
            guard bytes.count == digits else { return nil }
            var number: UInt32 = 0
            for byte in bytes {
                guard let digit = Character(Unicode.Scalar(byte)).hexDigitValue else { return nil }
                number = number * 16 + UInt32(digit)
            }
            return number
        }
    }

    /// `text` with each of `written` in it hidden, and each run of base64 that has one of `encoded` in it,
    /// broken into lines or not: as it is, and in a JSON string, an address, or one inside another.
    private static func without(_ written: Set<[UInt8]>, encoded: Set<[UInt8]>, in text: String) -> String {
        let plain = Reading(text)
        // What was written one way and then another is undone in every order, to the last. A text with more
        // in it than is worth undoing is left out whole, since what is under the rest was not looked for.
        var readings = [plain], undone = 0, size = 0
        while undone < readings.count {
            for one in [readings[undone].fromString, readings[undone].fromAddress].compactMap(\.self)
            where !readings.contains(where: { $0.bytes == one.bytes }) {
                size += one.bytes.count
                guard readings.count < 64, size <= 32 << 20 else { return "[redacted]" }
                readings.append(one)
            }
            undone += 1
        }
        var hidden: [Range<Int>] = []
        for reading in readings {
            let all = reading.bytes
            for one in written { hidden += found(one, in: all).map { reading.places[$0.lowerBound]..<reading.places[$0.upperBound] } }
            // With nothing between its words, and where each byte of that is.
            let solid = all.indices.filter { all[$0] > 0x20 }, joined = solid.map { all[$0] }
            for one in encoded {
                for run in found(one, in: joined) {
                    var (start, end) = (solid[run.lowerBound], solid[run.upperBound - 1] + 1)
                    // Not the letter of a line's end written out.
                    while start > 0, isLetter(all[start - 1]), !(start > 1 && all[start - 2] == UInt8(ascii: "\\")) { start -= 1 }
                    while end < all.count, isLetter(all[end]) { end += 1 }
                    hidden.append(reading.places[start]..<reading.places[end])
                }
            }
        }
        guard !hidden.isEmpty else { return text }
        var kept: [UInt8] = [], next = 0
        for range in hidden.sorted(by: { $0.lowerBound < $1.lowerBound }) where range.upperBound > next {
            if range.lowerBound >= next {
                kept += plain.bytes[next..<range.lowerBound]
                kept += Array("[redacted]".utf8)
            }
            next = range.upperBound
        }
        return String(decoding: kept + plain.bytes[next...], as: UTF8.self)
    }

    /// Everywhere `one` is in `all`.
    private static func found(_ one: [UInt8], in all: [UInt8]) -> [Range<Int>] {
        guard !one.isEmpty else { return [] }
        return all.withUnsafeBytes { all in
            var found: [Range<Int>] = [], from = 0
            while let base = all.baseAddress, from + one.count <= all.count, let place = memmem(base + from, all.count - from, one, one.count) {
                let start = UnsafeRawPointer(place) - base
                from = start + one.count
                found.append(start..<from)
            }
            return found
        }
    }

    private static func isLetter(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "0")...UInt8(ascii: "9"),
             UInt8(ascii: "+"), UInt8(ascii: "/"), UInt8(ascii: "-"), UInt8(ascii: "_"), UInt8(ascii: "="): true
        default: false
        }
    }

    enum Trouble: Error { case noSession, leftBehind }

    /// Takes away every Thing's agent from the guest's home, in every session: at a sign-out, when what
    /// hides the secrets in one goes too, and it would be kept again with them for the next login. Throws
    /// when one is left.
    func forget() throws {
        for session in folders(in: Self.projects).flatMap(folders(in:)) {
            let folder = session + ["subagents"]
            for (id, _) in Self.said(in: folder, under: home) {
                // The transcript first: without it the other names no agent.
                for name in [ThingAgent.transcript(id), ThingAgent.about(id)] { HomeFile.remove(named: name, in: folder, under: home) }
            }
        }
        guard working().isEmpty else { throw Trouble.leftBehind }
    }

    /// What is said of each agent of a Thing in `folder`, by its id.
    private static func said(in folder: [String], under home: URL) -> [(id: String, about: String)] {
        HomeFile.entries(in: folder, under: home).compactMap { entry in
            guard let id = ThingAgent.id(ofAbout: entry.name), let about = HomeFile.read(named: entry.name, in: folder, under: home).map({ String(decoding: $0, as: UTF8.self) }),
                  ThingAgent(id: id, about: about, changed: .distantPast, bytes: 0) != nil else { return nil }
            return (id, about)
        }
    }

    /// Puts an agent's transcript where `session` finds it: the one kept, or the guest's own of another
    /// session where that is as new or newer, which has what was said since. One the session has
    /// already, as new or newer, is left as it is.
    func putBack(_ agent: ThingAgent, transcript: Data, in session: String) throws {
        guard ThingAgent.isID(session), ThingAgent.isID(agent.id),
              let project = folders(in: Self.projects).first(where: { HomeFile.facts(named: "\(session).jsonl", in: $0, under: home) != nil })
        else { throw Trouble.noSession }
        let folder = project + [session, "subagents"], name = ThingAgent.transcript(agent.id)
        var agent = agent, transcript = transcript
        if let own = working().first(where: { $0.agent.id == agent.id && $0.agent.slug == agent.slug }), own.agent.changed >= agent.changed,
           let newer = HomeFile.read(named: name, in: own.folder, under: home) {
            (agent, transcript) = (own.agent, newer)
        }
        if let there = HomeFile.facts(named: name, in: folder, under: home), there.changed >= agent.changed { return }
        // The transcript last, since it is what says the agent is there.
        try HomeFile.replace(Data(agent.about.utf8), named: ThingAgent.about(agent.id), in: folder, under: home, dated: agent.changed)
        try HomeFile.replace(transcript, named: name, in: folder, under: home, dated: agent.changed)
    }

    private static let projects = [".claude", "projects"]

    private func folders(in folder: [String]) -> [[String]] {
        HomeFile.entries(in: folder, under: home).filter(\.isFolder).map { folder + [$0.name] }
    }
}
#endif
