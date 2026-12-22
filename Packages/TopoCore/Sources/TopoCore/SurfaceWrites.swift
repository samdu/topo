import Foundation

/// What a slot owes its `Surface` record: the part of a write this device made to its own copy of
/// the slot that the record does not have yet.
public enum SurfaceOwed: Codable, Equatable, Sendable {
    /// The slot as a whole as this device's copy holds it, its document and its images: a `set`,
    /// which replaces whatever the record holds.
    case whole
    /// Parts of the slot, laid on the record's document as it is when the save is made: these
    /// toggles' states, these images, and with `poll` the document's poll, each as this device's
    /// copy holds it now. A toggle's tap, `topo widget image` or `topo widget poll` changes only
    /// what it changed, so a write another device made meanwhile keeps the rest.
    case parts(toggles: Set<String>, images: Set<String>, poll: Bool = false)
    /// The slot is cleared.
    case clear

    public static func toggle(_ control: String) -> SurfaceOwed { .parts(toggles: [control], images: []) }
    public static func image(_ name: String) -> SurfaceOwed { .parts(toggles: [], images: [name]) }
    public static let poll = SurfaceOwed.parts(toggles: [], images: [], poll: true)

    /// What is owed once `next` is owed over this: a whole slot or a clear stands for everything
    /// before it, and parts gather. Parts over a clear not yet sent are the slot as a whole, since
    /// this device's copy is all there is of it.
    public func then(_ next: SurfaceOwed) -> SurfaceOwed {
        switch (self, next) {
        case (_, .whole), (_, .clear): return next
        case (.whole, .parts), (.clear, .parts): return .whole
        case (.parts(let toggles, let images, let poll), .parts(let moreToggles, let moreImages, let morePoll)):
            return .parts(toggles: toggles.union(moreToggles), images: images.union(moreImages), poll: poll || morePoll)
        }
    }

    // Written by hand in the shape Swift's own coding gave it, `{"parts": {"toggles": […],
    // "images": […]}}`, with `poll` written only when it is owed, so what an earlier build kept
    // (the phone's defaults, the hub's `_owed.json`) reads as parts with no poll, and what this
    // build keeps with no poll reads back in an earlier one.
    private enum Case: String, CodingKey { case whole, parts, clear }
    private enum Part: String, CodingKey { case toggles, images, poll }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Case.self)
        guard container.allKeys.count == 1, let key = container.allKeys.first else {
            throw DecodingError.dataCorrupted(.init(codingPath: container.codingPath, debugDescription: "not one case"))
        }
        switch key {
        case .whole: self = .whole
        case .clear: self = .clear
        case .parts:
            let parts = try container.nestedContainer(keyedBy: Part.self, forKey: .parts)
            self = .parts(toggles: try parts.decode(Set<String>.self, forKey: .toggles),
                          images: try parts.decode(Set<String>.self, forKey: .images),
                          poll: try parts.decodeIfPresent(Bool.self, forKey: .poll) ?? false)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: Case.self)
        switch self {
        case .whole: _ = container.nestedContainer(keyedBy: Part.self, forKey: .whole)
        case .clear: _ = container.nestedContainer(keyedBy: Part.self, forKey: .clear)
        case .parts(let toggles, let images, let poll):
            var parts = container.nestedContainer(keyedBy: Part.self, forKey: .parts)
            try parts.encode(toggles, forKey: .toggles)
            try parts.encode(images, forKey: .images)
            if poll { try parts.encode(true, forKey: .poll) }
        }
    }
}

/// A device's writes to the slots' `Surface` records, whichever device it is: the phone, the hub,
/// any device the mind or the person writes a widget from. A slot belongs to the person, not to
/// the device that wrote it, so no device refuses another's write and none sweeps another's
/// records; a conflict is settled on the record.
///
/// - Every write is a read, then a save under the read's change tag (`SurfaceRecords`). A save
///   refused for its tag is read and made again over what is there now, up to three times a
///   pass: the last writer wins, and nothing is written over a record its writer has not read.
/// - What is saved is made from that read (`compose`): a whole slot replaces the record's, and
///   parts (a toggle's state, an image) are laid on the record's document as it is, so a write
///   another device made meanwhile keeps everything the parts do not name.
/// - The revision is the slot's, on the record: each save is the read's revision + 1, or the
///   writer's own revision for the slot where that is higher (`Target.save`). No device keeps a
///   counter the others must respect.
/// - `runner` says who wrote last, and decides nothing.
///
/// A device's own write reaches its own copy first and the record after, so what the device draws
/// never waits on iCloud: what is owed is kept (`keep`, `expect`) before the copy is written, so a
/// process ended between the two still owes it, and is sent by passes run one at a time, nothing
/// sent for a slot between `expect` and the write. A save carries everything owed when it is
/// composed, so once it lands the slot owes only what was owed it after that; a write owed while
/// a pass runs makes the pass go round again. A pass that leaves anything owed is followed by another after `retry`, where one
/// is given; otherwise the device's next write, launch or sign-in sends it.
///
/// `forget` ends a login: what it owed is dropped, and a pass in flight sends nothing after it,
/// the check made after the read each write is made over and before the write is sent.
@MainActor
public final class SurfaceWrites {
    /// What one attempt writes, made from the read it goes over.
    public enum Target: Equatable, Sendable {
        /// The record made this document and these images. `revision` is the writer's own for the
        /// slot, which the save takes when it is past the read's; otherwise the read's + 1.
        case save(document: String, images: [String: Data], revision: Int)
        /// The record cleared: a tombstone, when it holds a slot.
        case clear
        /// Nothing to write, and nothing owed: the record already says it, or the parts have
        /// nothing left to go on (the slot was cleared, the toggle is gone from its document).
        case settled
        /// Not now: something this device holds cannot be read whole just now, so nothing is sent
        /// in part, and the slot stays owed.
        case later
    }

    public typealias Compose = @MainActor (_ slot: String, _ owed: SurfaceOwed, _ read: SurfaceRecords.Read) -> Target

    /// Nil where the process cannot reach the records.
    private let records: @MainActor () -> SurfaceRecords?
    /// The device id saves are made as: provenance.
    public let runner: String
    private let ensureZone: @Sendable () async throws -> Void
    /// Asked after each read and before the write made over it: whether this device may write the
    /// person's slots now. The phone's is its role record, read then, which a takeover writes as
    /// viewer before the new primary writes anything, so a demoted phone that has not yet noticed
    /// sends nothing over what the new primary wrote. A throw is a no for now: the slot stays owed.
    private let mayWrite: @MainActor () async throws -> Bool
    private let compose: Compose
    /// Keeps what is owed where a relaunch finds it. A throw leaves what was kept as it was: an
    /// `expect` refused so, and anything else kept again at the next change or pass (`unkept`).
    private let keep: @MainActor ([String: SurfaceOwed]) throws -> Void
    private let now: @MainActor () -> Date
    private let retry: Duration?
    /// Told each save that landed, with the revision the record took.
    private let saved: @MainActor (String, Int) -> Void

    /// Each waiting slot and what it owes.
    public private(set) var owed: [String: SurfaceOwed]
    /// Counts the logins ended (`forget`). A pass reads it at its start and before each write it
    /// sends, so that nothing it read before a login ended is written after it.
    private var logins = 0
    private var running: Task<Void, Never>?
    private var again = false
    private var retrying: Task<Void, Never>?
    /// Each slot's mark: moved by every write this device owes it and every save of the slot that
    /// lands, so a follower that samples it before a read knows whether its read is older than
    /// something this device did to the slot (`mark(_:)`).
    private var marks: [String: Int] = [:]
    /// Each slot's count of writes owed it (`owe`, `expect`, `unexpect`) and nothing else: what
    /// `unexpect` judges by, since a save landing says nothing about the write it takes back.
    private var owings: [String: Int] = [:]
    /// Whether the last keep failed, so what is owed is kept again at the next pass.
    private var unkept = false
    /// The slots whose save is on its way, each with what was owed it since that save was made:
    /// once the save lands, that alone is still owed, since the save carried everything before it.
    private var since: [String: SurfaceOwed?] = [:]
    /// The slots about to be written (`expect`) and not yet (`owe`): what each owed before, which
    /// `unexpect` puts back, and its mark then. Nothing is sent for such a slot, since its copy
    /// still holds what the write will replace.
    private var expected: [String: (owing: Int, owed: SurfaceOwed?, since: SurfaceOwed??)] = [:]
    /// Run at the end of each pass, before the loop decides whether to go round again: a suite's
    /// way into the moment a write can land between the last pass and the loop's end.
    public var afterPass: (@MainActor () -> Void)?

    public init(records: @escaping @MainActor () -> SurfaceRecords?, runner: String,
                ensureZone: @escaping @Sendable () async throws -> Void,
                mayWrite: @escaping @MainActor () async throws -> Bool = { true },
                compose: @escaping Compose,
                owed: [String: SurfaceOwed], keep: @escaping @MainActor ([String: SurfaceOwed]) throws -> Void,
                now: @escaping @MainActor () -> Date = { Date() }, retry: Duration? = nil,
                saved: @escaping @MainActor (String, Int) -> Void = { _, _ in }) {
        self.records = records
        self.runner = runner
        self.ensureZone = ensureZone
        self.mayWrite = mayWrite
        self.compose = compose
        self.owed = owed
        self.keep = keep
        self.now = now
        self.retry = retry
        self.saved = saved
    }

    /// The slots whose record is behind this device's copy.
    public var pending: Set<String> { Set(owed.keys) }

    /// The slot's mark now: a follower samples it before a read that may be applied to this
    /// device's copy, and leaves the slot as it is when the mark has moved by the time it applies
    /// it, since its read may be older than a write of this device's own.
    public func mark(_ slot: String) -> Int { marks[slot, default: 0] }

    /// Every slot's mark now, sampled before a read of every record (`mark(_:)`).
    public var allMarks: [String: Int] { marks }

    private func touch(_ slot: String) { marks[slot, default: 0] += 1 }

    /// Keeps `owed`, or marks it to be kept again at the next pass.
    private func store() {
        do {
            try keep(owed)
            unkept = false
        } catch {
            unkept = true
        }
    }

    /// Owes `slot` its record `what`, over anything it owed already. Sends nothing: `flush` does.
    public func owe(_ what: SurfaceOwed, slot: String) {
        owed[slot] = owed[slot].map { $0.then(what) } ?? what
        if let after = since[slot] { since[slot] = .some(after.map { $0.then(what) } ?? what) }
        expected[slot] = nil
        owings[slot, default: 0] += 1
        touch(slot)
        store()
        // Seen by a pass in flight in this same job, so it goes round again for this write.
        if running != nil { again = true }
    }

    /// The slot is about to be written: owes it `what`, kept before anything else changes, so a
    /// process ended before the write still owes it, and sends nothing for the slot until `owe`
    /// says the write was made or `unexpect` that it was not. Throws, owing nothing more, when
    /// what is owed cannot be kept: the write is not to be made.
    public func expect(_ what: SurfaceOwed, slot: String) throws {
        var next = owed
        next[slot] = owed[slot].map { $0.then(what) } ?? what
        try keep(next)
        unkept = false
        let before = (owed: owed[slot], since: since[slot])
        owed = next
        if let after = since[slot] { since[slot] = .some(after.map { $0.then(what) } ?? what) }
        owings[slot, default: 0] += 1
        touch(slot)
        expected[slot] = (owing: owings[slot, default: 0], owed: before.owed, since: before.since)
        if running != nil { again = true }
    }

    /// The write `expect` was told of was not made: the slot owes what it owed before, unless
    /// another write was owed it since. A save that landed meanwhile carried what was owed before
    /// the expect, so what is put back is what was owed after that save was made.
    public func unexpect(slot: String) {
        guard let before = expected.removeValue(forKey: slot), before.owing == owings[slot, default: 0] else { return }
        owed[slot] = before.owed
        if let after = before.since, since[slot] != nil { since[slot] = after }
        owings[slot, default: 0] += 1
        touch(slot)
        store()
    }

    /// A login ended: nothing it owed is sent, and a pass in flight sends nothing more.
    public func forget() {
        logins += 1
        owed = [:]
        expected = [:]
        for slot in since.keys { since[slot] = .some(nil) }
        store()
        if running != nil { again = true }
    }

    /// Sends what is owed, one pass at a time: a flush asked for while one runs makes it go round
    /// again, and waits for it. The loop lets go of `running` in the same turn as its last look at
    /// `again`, so a flush asked for after that look starts a pass of its own rather than waiting
    /// on one that has already ended.
    public func flush() async {
        if let running {
            again = true
            await running.value
            return
        }
        let task = Task { @MainActor in
            repeat {
                again = false
                await pass()
                afterPass?()
            } while again
            running = nil
            scheduleRetry()
        }
        running = task
        await task.value
    }

    private func scheduleRetry() {
        guard let retry, !owed.isEmpty || unkept, retrying == nil else { return }
        retrying = Task { @MainActor [weak self] in
            try? await Task.sleep(for: retry)
            guard let self, !Task.isCancelled else { return }
            self.retrying = nil
            await self.flush()
        }
    }

    private func pass() async {
        if unkept { store() }
        guard !owed.isEmpty else { return }
        guard let records = records() else {
            say("surfaces: no records to reach just now; still owed: \(owed.keys.sorted().joined(separator: ", "))")
            return
        }
        let login = logins
        do {
            try await ensureZone()
        } catch {
            guard logins == login else { return }
            say("surfaces: the zone could not be made sure of (\(CloudLog.describe(error))); still owed: \(owed.keys.sorted().joined(separator: ", "))")
            return
        }
        for slot in owed.keys.sorted() {
            guard logins == login else { return }
            do {
                try await write(slot, records, login: login)
            } catch {
                guard logins == login else { return }
                say("surfaces: \(slot) not written (\(CloudLog.describe(error))); still owed")
            }
        }
    }

    /// The slot's record made what it owes over a fresh read, one compare-and-set at a time. What
    /// is sent is composed from what the slot owes as the save is made, not as the pass began, and
    /// once it lands the slot owes only what was owed it after that (`since`), so a save that
    /// landed is never sent again over what another device wrote after it.
    private func write(_ slot: String, _ records: SurfaceRecords, login: Int) async throws {
        for _ in 0..<3 {
            let read = try await records.read(slot: slot)
            // Asked after the read: a takeover that wrote the slot before it was read had already
            // said so here.
            guard try await mayWrite() else {
                guard logins == login else { return }
                say("surfaces: \(slot) not written: this device may not write the slots now (its role says viewer); still owed")
                return
            }
            // Made from the read and sent with nothing awaited between: the login is checked, and
            // the device's copy read, as the last steps before the write leaves.
            guard logins == login, let what = owed[slot], expected[slot] == nil else { return }
            since[slot] = .some(nil)
            defer { since[slot] = nil }
            do {
                switch compose(slot, what, read) {
                case .later:
                    if case .unreadable = read, what != .whole {
                        say("surfaces: \(slot) not written: its record cannot be read just now; still owed")
                    } else {
                        say("surfaces: \(slot) not written: this device's copy cannot be read just now; still owed")
                    }
                    return
                case .settled:
                    if case .live = read {
                        say("surfaces: \(slot) settled: the record at revision \(read.revision) already has what was owed, or nothing owed can be laid on it")
                    } else {
                        say("surfaces: \(slot) settled: no live record to lay what was owed on")
                    }
                case .clear:
                    if try await records.clear(slot: slot, runner: runner, at: now(), over: read) == nil {
                        say("surfaces: \(slot) had no record to clear")
                    } else {
                        say("surfaces: \(slot) cleared at revision \(read.revision + 1)")
                    }
                case .save(let document, let images, let own):
                    let revision = max(read.revision + 1, own)
                    try await records.save(SurfaceRecord(slot: slot, document: document, revision: revision, updated: now(),
                                                         runner: runner, images: images), over: read)
                    say("surfaces: \(slot) saved at revision \(revision)")
                    guard logins == login else { return }
                    saved(slot, revision)
                }
            } catch RecordDatabaseError.serverRecordChanged {
                // Another device wrote the slot since the read: read again, and made again over
                // what it wrote, with everything owed meanwhile.
                say("surfaces: \(slot) moved since its read at revision \(read.revision)")
                continue
            }
            // Landed, or nothing to send: what was owed since is all that is still owed.
            guard logins == login else { return }
            let rest = since[slot] ?? nil
            owed[slot] = rest
            // A write expected meanwhile is taken back to what was owed after this save was made.
            if var waiting = expected[slot] {
                waiting.owed = waiting.since ?? nil
                waiting.since = nil
                expected[slot] = waiting
            }
            touch(slot)
            store()
            return
        }
        guard logins == login else { return }
        say("surfaces: \(slot) moved under three reads in a row; still owed")
    }

    /// The `cloud` category, where a slot's write says what became of it: the slot's name and
    /// revisions alone, never what the slot holds.
    static let log = TopoLog(.cloud)

    /// What the writes said in the `cloud` log, the latest last: the last 20 lines.
    public private(set) var said: [String] = []

    private func say(_ line: String) {
        said = Array((said + [line]).suffix(20))
        Self.log.notice(line)
    }

    // MARK: Keeping what is owed

    /// What is owed as kept: JSON of each slot's `SurfaceOwed`. The earlier form, a slot's
    /// `save` or `delete`/`clear` as a string, is read too.
    public static func decode(_ data: Data?) -> [String: SurfaceOwed] {
        guard let data else { return [:] }
        if let owed = try? JSONDecoder().decode([String: SurfaceOwed].self, from: data) { return owed }
        if let earlier = try? JSONDecoder().decode([String: String].self, from: data) { return decode(earlier) }
        return [:]
    }

    /// The earlier form, a slot's `save`, or `delete` or `clear`, as a string.
    public static func decode(_ earlier: [String: String]) -> [String: SurfaceOwed] {
        earlier.compactMapValues { $0 == "save" ? .whole : ["delete", "clear"].contains($0) ? .clear : nil }
    }

    public static func encode(_ owed: [String: SurfaceOwed]) -> Data? {
        owed.isEmpty ? nil : try? JSONEncoder().encode(owed)
    }
}
