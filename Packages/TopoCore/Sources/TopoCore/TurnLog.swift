import Foundation

/// A device on the Apple ID: a phone, the hub, a viewer. Its raw value is
/// stable across launches (the app stores it) and unique across devices.
public struct DeviceID: Hashable, Sendable, Codable, RawRepresentable, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public var description: String { rawValue }
}

/// Names one turn: the device that wrote it and its sequence number on that
/// device. Sequence numbers start at 1 and have no gaps per device.
public struct TurnRef: Hashable, Sendable, Codable, Comparable, CustomStringConvertible {
    public let device: DeviceID
    public let sequence: Int64

    public init(device: DeviceID, sequence: Int64) {
        self.device = device
        self.sequence = sequence
    }

    public var description: String { "\(device.rawValue)/\(sequence)" }

    public static func < (a: TurnRef, b: TurnRef) -> Bool {
        (a.device.rawValue, a.sequence) < (b.device.rawValue, b.sequence)
    }

    /// Parses the form `device/sequence`. The device may itself contain slashes.
    public init?(parsing string: String) {
        guard let slash = string.lastIndex(of: "/"),
              let seq = Int64(string[string.index(after: slash)...]) else { return nil }
        self.init(device: DeviceID(String(string[..<slash])), sequence: seq)
    }
}

public enum TurnRole: String, Sendable, Codable, CaseIterable {
    case person
    case assistant
}

/// One turn of the transcript. Immutable once written.
///
/// `parents` are the turns this one continues from. A turn written in
/// sequence has one parent, the previous head. A turn written after the log
/// has forked lists every head as a parent, which is how a fork is carried
/// on: the reader sees the branches, the next turn joins them.
public struct Turn: Hashable, Sendable, Identifiable {
    public static let recordType = "Turn"
    static let recordPrefix = "turn/"

    public let ref: TurnRef
    public let parents: [TurnRef]
    public let role: TurnRole
    public let text: String
    public let at: Date
    /// Marks the append that wrote this turn. A retry after a lost
    /// acknowledgement carries the same nonce, which is how the writer
    /// tells its own turn from another writer's at the same sequence.
    /// Empty when the record carried none: such a turn is nobody's retry.
    public let nonce: String

    public var id: TurnRef { ref }

    public init(ref: TurnRef, parents: [TurnRef], role: TurnRole, text: String, at: Date, nonce: String = UUID().uuidString) {
        self.ref = ref
        self.parents = parents
        self.role = role
        self.text = text
        self.at = at
        self.nonce = nonce
    }

    public static func recordID(for ref: TurnRef) -> RecordID {
        RecordID(recordPrefix + ref.description)
    }

    /// How a turn record, and the marker written beside it, are named. The
    /// marker is what makes a retry find its turn after a restart: creating
    /// it again fails, and the version on the server says where the turn
    /// went.
    static let naming = RecordNaming(prefix: recordPrefix, markerType: "Append",
                                     markerPrefix: "append/", markerField: "turn")

    /// The ref a turn record's name carries, whatever the rest of it holds.
    public static func ref(ofRecordNamed name: String) -> TurnRef? {
        guard name.hasPrefix(recordPrefix) else { return nil }
        return TurnRef(parsing: String(name.dropFirst(recordPrefix.count)))
    }

    /// The record for a new turn. Its tag is nil: the save is create-only.
    var record: Record {
        Record(type: Turn.recordType, id: Turn.recordID(for: ref), fields: [
            "device": .string(ref.device.rawValue),
            "sequence": .int(ref.sequence),
            "parents": .strings(parents.map(\.description)),
            "role": .string(role.rawValue),
            "text": .string(text),
            "at": .date(at),
            "nonce": .string(nonce),
        ])
    }

    /// Nil if the record is not a well-formed turn: a sequence below 1 is
    /// not one, and so is a record whose fields name a different ref from
    /// its record name, which would otherwise let one record stand in for
    /// another. An absent `parents` field reads as no parents, since
    /// CloudKit may drop an empty list, and an absent `nonce` reads as
    /// empty, so a record written without one still reads as a turn.
    public init?(record: Record) {
        guard record.type == Turn.recordType,
              let device = record.string("device"),
              let sequence = record.int("sequence"), sequence >= 1,
              Turn.ref(ofRecordNamed: record.id.name) == TurnRef(device: DeviceID(device), sequence: sequence),
              let roleString = record.string("role"), let role = TurnRole(rawValue: roleString),
              let text = record.string("text"),
              let at = record.date("at") else { return nil }
        let parentStrings = record.strings("parents") ?? []
        let parents = parentStrings.compactMap(TurnRef.init(parsing:))
        guard parents.count == parentStrings.count else { return nil }
        self.init(ref: TurnRef(device: DeviceID(device), sequence: sequence),
                  parents: parents, role: role, text: text, at: at,
                  nonce: record.string("nonce") ?? "")
    }
}

/// Everything read from the log, as a graph of turns.
///
/// A transcript is complete when every parent a turn names is present and
/// every device's sequence runs from 1 with no gaps. An incomplete one has
/// turns the reader could not see: records not yet visible to the query,
/// or records that do not parse. Its `heads` may name a fork that never
/// happened, so nothing continues from an incomplete transcript.
public struct Transcript: Sendable {
    public let turns: [TurnRef: Turn]

    /// Turns no other turn continues from, sorted. One head is a straight
    /// line; more than one is a fork the next turn should carry on from.
    public let heads: [TurnRef]

    /// Refs the log must hold and this read did not: parents named by a
    /// turn but absent, sequence numbers missing from a device's run, and
    /// records whose name parses but whose fields do not. In a read of the log's end alone, also a
    /// turn that the read could not settle: it is in the log, and what is missing is whether
    /// anything continues it.
    public let missing: Set<TurnRef>

    /// Records of the turn type whose name is not a ref with a sequence of
    /// 1 or more. Nothing can be said about them.
    public let unreadable: [RecordID]

    /// Refs this read fetched by ID, which is read-your-writes, and found no record at: each
    /// known device's next sequence number. A writer whose next append is one of them has
    /// nothing of its own in the log that the read does not hold.
    public internal(set) var free: Set<TurnRef> = []

    /// In a read of the log's end alone (`TurnTail`), how many of each device's turns lie before
    /// it: they are in the log, are not here, and are not `missing`. Empty for the whole log.
    public let before: [DeviceID: Int64]
    /// In a read of the log's end, turns known to have been continued: named as a parent by a turn
    /// the reader saw and left out, or written before a person's turn it saw.
    let continued: Set<TurnRef>

    /// Whether `ref` is a turn from before a read of the log's end.
    public func precedes(_ ref: TurnRef) -> Bool { ref.sequence <= before[ref.device] ?? 0 }

    public init(turns: [Turn], missing: Set<TurnRef> = [], unreadable: [RecordID] = []) {
        self.init(turns: turns, missing: missing, unreadable: unreadable, before: [:], continued: [])
    }

    init(turns: [Turn], missing: Set<TurnRef>, unreadable: [RecordID] = [], before: [DeviceID: Int64], continued: Set<TurnRef>) {
        var byRef: [TurnRef: Turn] = [:]
        for t in turns { byRef[t.ref] = t }
        var missing = missing
        var lastSeen: [DeviceID: Int64] = [:]
        for t in turns {
            for p in t.parents where byRef[p] == nil && p.sequence > before[p.device] ?? 0 { missing.insert(p) }
            lastSeen[t.ref.device] = max(lastSeen[t.ref.device] ?? 0, t.ref.sequence)
        }
        for (device, last) in lastSeen {
            let first = (before[device] ?? 0) + 1
            guard first <= last else { continue }
            for seq in first...last where byRef[TurnRef(device: device, sequence: seq)] == nil {
                missing.insert(TurnRef(device: device, sequence: seq))
            }
        }
        let referenced = Set(turns.flatMap(\.parents)).union(continued)
        self.before = before
        self.continued = continued
        self.turns = byRef
        self.heads = byRef.keys.filter { !referenced.contains($0) }.sorted()
        self.missing = missing
        self.unreadable = unreadable
    }

    public var isEmpty: Bool { turns.isEmpty }
    public var isForked: Bool { heads.count > 1 }
    public var isComplete: Bool { missing.isEmpty && unreadable.isEmpty }

    public subscript(ref: TurnRef) -> Turn? { turns[ref] }

    /// Every present turn reachable from `ref` through parents, including
    /// `ref` itself if present. Missing turns are not followed.
    public func ancestry(of ref: TurnRef) -> Set<TurnRef> {
        var seen: Set<TurnRef> = []
        var stack = [ref]
        while let next = stack.popLast() {
            guard let turn = turns[next], seen.insert(next).inserted else { continue }
            stack.append(contentsOf: turn.parents)
        }
        return seen
    }

    /// The turns only `head` reaches, in order: what happened on that
    /// branch and on no other. On a forked log this is the "meanwhile, on
    /// the phone" material; with a single head it is the whole log.
    public func exclusive(to head: TurnRef) -> [Turn] {
        var others: Set<TurnRef> = []
        for h in heads where h != head { others.formUnion(ancestry(of: h)) }
        return ordered(ancestry(of: head).subtracting(others))
    }

    /// Every turn, parents before children, ties broken by time then ref.
    public var ordered: [Turn] { ordered(Set(turns.keys)) }

    private func ordered(_ refs: Set<TurnRef>) -> [Turn] {
        var children: [TurnRef: [TurnRef]] = [:]
        var pending: [TurnRef: Int] = [:]
        for ref in refs {
            let parents = (turns[ref]?.parents ?? []).filter(refs.contains)
            pending[ref] = parents.count
            for parent in parents { children[parent, default: []].append(ref) }
        }
        var ready = Set(refs.filter { pending[$0] == 0 && turns[$0] != nil })
        var out: [Turn] = []
        while let next = ready.min(by: { (turns[$0]!.at, $0) < (turns[$1]!.at, $1) }) {
            ready.remove(next)
            out.append(turns[next]!)
            for child in children[next] ?? [] {
                pending[child]! -= 1
                if pending[child] == 0 { ready.insert(child) }
            }
        }
        // A damaged record can name parents in a cycle, which leaves its turns with a parent
        // that never places. They are still turns somebody wrote, so they go on the end rather
        // than off the screen.
        if out.count < refs.count {
            let placed = Set(out.map(\.ref))
            out += refs.compactMap { placed.contains($0) ? nil : turns[$0] }.sorted { ($0.at, $0.ref) < ($1.at, $1.ref) }
        }
        return out
    }
}

public enum TurnLogError: Error, Sendable {
    /// Other writers for this device kept taking every sequence number the
    /// writer reached for. Each loss means another writer got its turn in.
    case sequenceContended(DeviceID)
    /// The transcript is missing turns; continuing from it would write a
    /// fork that never happened. Read again once they are visible.
    case incompleteTranscript(missing: Set<TurnRef>, unreadable: [RecordID])
    /// A marker for this nonce exists but the turn it names cannot be read.
    /// The two are written atomically, so this is a damaged log.
    case markerWithoutTurn(nonce: String)
}

/// Reads the append-only log.
public struct TurnLog: Sendable {
    let database: any RecordDatabase
    let tail: TurnTail?

    /// With a `tail`, a read whose change feed is slow to answer is of the log's end alone.
    public init(database: any RecordDatabase, tail: TurnTail? = nil) {
        self.database = database
        self.tail = tail
    }

    /// The whole log. A record that does not parse is reported in the
    /// transcript's `missing` (by the ref its name carries) or `unreadable`.
    ///
    /// The records come from the zone's change feed, not a query: it needs
    /// no index and misses no record. The feed is eventually consistent and
    /// a newest turn it has not caught up with leaves no gap behind it, so
    /// after it every known device's next sequence is fetched by ID, which
    /// is read-your-writes; one that exists is reported missing. A device
    /// none of whose turns the feed returned cannot be probed this way; a
    /// writer checks its own newest turn itself before continuing.
    public func read() async throws -> Transcript {
        try await probed(try await feed()).transcript
    }

    /// The first half of `read()`: the turns the zone's change feed holds, with nothing fetched by
    /// ID, so a newest turn the feed has not caught up with is not yet reported missing. A reader
    /// that finds nothing in it to act on needs no more; one that does goes on with `probed`.
    /// With a `tail`, a feed that has not answered within its patience is not waited for, and
    /// this is the log's end (`Transcript.before`).
    public func feed() async throws -> Transcript {
        let whole = { @Sendable [database] in Self.transcript(from: try await database.records(ofType: Turn.recordType)) }
        guard let tail else { return try await whole() }
        return try await tail.read(database, feed: whole)
    }

    /// What the log's `tail` keeps between reads is let go (a sign-out).
    public func forget() async { await tail?.forget() }

    /// The second half of `read()`: `seen`, a `feed()`, with every known device's next sequence
    /// number fetched by ID and one that exists reported missing, and `also` fetched in the same
    /// request: records the reader wants as of the same moment, one round trip instead of two.
    /// Those of `also` that exist are in `fetched`; nothing is fetched when there is nothing to.
    ///
    /// `through` is a turn the reader was told was just saved (a phone's word after its save): it
    /// and the turn after it on its device are fetched in the same request, and the turn, found and
    /// well formed, is read into the transcript, since a fetch by ID is read-your-writes and a turn
    /// is never changed once written. The one after it is probed as every device's next is, so a
    /// later turn of that device leaves the read incomplete; and the turn found missing, or not a
    /// turn, is a ref the log must hold and this read did not.
    public func probed(_ seen: Transcript, also: [RecordID] = [], through: TurnRef? = nil) async throws -> (transcript: Transcript, fetched: [RecordID: Record]) {
        var last = seen.before
        for ref in seen.turns.keys { last[ref.device] = max(last[ref.device] ?? 0, ref.sequence) }
        for ref in seen.missing { last[ref.device] = max(last[ref.device] ?? 0, ref.sequence) }
        var probes = last.map { TurnRef(device: $0.key, sequence: $0.value + 1) }
        if let through, seen[through] == nil {
            let after = TurnRef(device: through.device, sequence: through.sequence + 1)
            probes = probes.filter { $0 != through } + (probes.contains(after) ? [] : [after])
        }
        let named = through.flatMap { seen[$0] == nil ? $0 : nil }
        let ids = probes.map(Turn.recordID(for:)) + (named.map { [Turn.recordID(for: $0)] } ?? [])
        let asked = ids + also.filter { !ids.contains($0) }
        guard !asked.isEmpty else { return (seen, [:]) }
        let present = try await database.fetch(asked)
        let hidden = probes.filter { present[Turn.recordID(for: $0)] != nil }
        var read = seen
        if let named {
            let told = present[Turn.recordID(for: named)].flatMap(Turn.init(record:))
            read = Transcript(turns: Array(seen.turns.values) + (told.map { [$0] } ?? []),
                              missing: seen.missing.union(hidden).union(told == nil ? [named] : []),
                              unreadable: seen.unreadable, before: seen.before, continued: seen.continued)
        } else if !hidden.isEmpty {
            read = Transcript(turns: Array(seen.turns.values), missing: seen.missing.union(hidden), unreadable: seen.unreadable,
                              before: seen.before, continued: seen.continued)
        }
        read.free = Set(probes).subtracting(hidden)
        return (read, present.filter { also.contains($0.key) })
    }

    /// Records of the log's zone by ID, for a reader that wants one beside the log and did not
    /// have it fetched with a read (`probed`'s `also`).
    public func records(_ ids: [RecordID]) async throws -> [RecordID: Record] {
        try await database.fetch(ids)
    }

    /// The ID of the marker an append under `nonce` saves: fetched beside other records, its
    /// presence says the append went through (`turn(marker:nonce:)`).
    public static func markerID(appendedUnder nonce: String) -> RecordID {
        Turn.naming.markerID(nonce: nonce)
    }

    /// The turn an append under `nonce` wrote, if that append went through:
    /// the marker named by the nonce says which turn, and the turn is fetched
    /// by ID. Nil when no such append has landed. `markerWithoutTurn` when
    /// the marker exists and its turn cannot be read.
    public func turn(appendedUnder nonce: String) async throws -> Turn? {
        try await turn(marker: try await database.fetch(Turn.naming.markerID(nonce: nonce)), nonce: nonce)
    }

    /// `turn(appendedUnder:)` with the marker already fetched (`markerID(appendedUnder:)`), nil
    /// when it was not there: the turn it names is fetched by ID.
    public func turn(marker: Record?, nonce: String) async throws -> Turn? {
        guard let marker else { return nil }
        guard let named = marker.string(Turn.naming.markerField),
              let record = try await database.fetch(Turn.naming.recordID(named: named)),
              let turn = Turn(record: record) else {
            throw TurnLogError.markerWithoutTurn(nonce: nonce)
        }
        return turn
    }

    /// One device's turns after a sequence number, in sequence order.
    /// `after: 0` is everything that device wrote.
    public func read(device: DeviceID, after sequence: Int64) async throws -> [Turn] {
        let records = try await database.query(RecordQuery(type: Turn.recordType, filters: [
            .init("device", .equals, .string(device.rawValue)),
            .init("sequence", .greaterThan, .int(sequence)),
        ]))
        return records.compactMap(Turn.init(record:)).sorted { $0.ref.sequence < $1.ref.sequence }
    }

    /// A writer for this device, starting after its last written turn. The query gives the turns to
    /// start from, and its index can be behind, so the numbers past them are asked for by ID
    /// (`stored`). A hole in the device's run is filled first (`fillHoles`): only its own writer
    /// may, and until it has no device continues the log.
    public func writer(for device: DeviceID) async throws -> TurnWriter {
        let (turns, last) = try await stored(by: device)
        try await fillHoles(in: turns, through: last, of: device)
        return TurnWriter(database: database, device: device, next: last + 1)
    }

    /// The turns of `device` the log holds, by sequence number, and the last number that has a
    /// record: the query's, and from there every record found by ID, a window at a time, until a
    /// window holds none. A window and not the next number alone, since the number after a turn can
    /// be one that was stepped over, with the turns past it not in the query's index yet.
    private func stored(by device: DeviceID) async throws -> (turns: [Int64: Turn], last: Int64) {
        var turns = Dictionary(try await read(device: device, after: 0).map { ($0.ref.sequence, $0) }, uniquingKeysWith: { first, _ in first })
        var last = turns.keys.max() ?? 0
        while true {
            let window = (last + 1)...(last + 16)
            let there = try await database.fetch(window.map { Turn.recordID(for: TurnRef(device: device, sequence: $0)) })
            guard let newest = window.last(where: { there[Turn.recordID(for: TurnRef(device: device, sequence: $0))] != nil }) else {
                return (turns, last)
            }
            for turn in there.values.compactMap(Turn.init(record:)) { turns[turn.ref.sequence] = turn }
            last = newest
        }
    }

    /// What a turn that fills a hole says, to the person and the mind alike.
    public static let holeText = "(Topo skipped a place in the conversation here. Nothing that was said is missing.)"

    /// Writes a turn at every sequence number `device` stepped over: one below its `last` that
    /// no record has, asked by ID, since the query's index can be behind. A record there that does
    /// not parse is left alone. Each fill is create-only and continues the device's turn before it
    /// when that is the mind's; after a person's it continues nothing, or it would read as the
    /// reply they are owed. The next person's turn joins it to the rest as it joins any fork.
    private func fillHoles(in turns: [Int64: Turn], through last: Int64, of device: DeviceID) async throws {
        guard last > 0 else { return }
        var held = turns
        let unseen = (1...last).filter { held[$0] == nil }
        var at = turns.min { $0.key < $1.key }?.value.at ?? Date()
        for start in stride(from: 0, to: unseen.count, by: 200) {
            let some = unseen[start..<min(start + 200, unseen.count)]
            let there = try await database.fetch(some.map { Turn.recordID(for: TurnRef(device: device, sequence: $0)) })
            for sequence in some {
                let ref = TurnRef(device: device, sequence: sequence)
                guard there[Turn.recordID(for: ref)] == nil else { continue }
                let previous = held[sequence - 1]
                at = previous?.at ?? at
                let nonce = "hole/\(ref)"
                let turn = Turn(ref: ref, parents: previous.flatMap { $0.role == .assistant ? [$0.ref] : nil } ?? [],
                                role: .assistant, text: Self.holeText, at: at, nonce: nonce)
                do {
                    _ = try await database.save([Turn.naming.marker(nonce: nonce, device: device, sequence: sequence), turn.record])
                    held[sequence] = turn
                    Perf.mark("log.hole.filled \(ref)")
                } catch RecordDatabaseError.serverRecordChanged {
                    // Another writer of this device's filled it first.
                }
            }
        }
    }

    static func transcript(from records: [Record]) -> Transcript {
        var turns: [Turn] = []
        var missing: Set<TurnRef> = []
        var unreadable: [RecordID] = []
        for record in records {
            if let turn = Turn(record: record) {
                turns.append(turn)
            } else if let ref = Turn.ref(ofRecordNamed: record.id.name), ref.sequence >= 1 {
                missing.insert(ref)
            } else {
                unreadable.append(record.id)
            }
        }
        return Transcript(turns: turns, missing: missing, unreadable: unreadable)
    }
}

/// Appends turns for one device. Each append creates a new record and never
/// touches an existing one, under a sequence number that is this device's
/// alone; the writing itself is `SequenceAppender`, which is also what makes
/// an append idempotent under retry.
public actor TurnWriter {
    private let appender: SequenceAppender
    public nonisolated let device: DeviceID

    init(database: any RecordDatabase, device: DeviceID, next: Int64) {
        self.device = device
        self.appender = SequenceAppender(database: database, naming: Turn.naming, device: device, next: next)
    }

    /// The ref the next append will take, barring contention.
    public var nextRef: TurnRef {
        get async { TurnRef(device: device, sequence: await appender.nextSequence) }
    }

    /// Appends a turn continuing from `parents`. Pass the transcript's heads
    /// to carry on from wherever the log is, fork included. A person's turn is never appended this
    /// way but with `append(_:_:continuing:)`: that one continues every head its writer knows is
    /// what a read of the log's end settles the turns before it by (`TurnTail`). Appends on one
    /// writer run one at a time, in the order they were called. `nonce`
    /// identifies this append; pass the same one again when retrying after
    /// `unavailable`, and leave it to default otherwise. An empty nonce is
    /// replaced by a fresh one: it could never name a marker.
    public func append(_ role: TurnRole, _ text: String, parents: [TurnRef], at: Date = Date(),
                       nonce: String = UUID().uuidString) async throws -> Turn {
        try await appended(role, text, parents: parents, at: at, nonce: nonce, save: nil)
    }

    /// Appends a turn in one atomic batch with a heartbeat of `lease`, so the
    /// turn lands only if no other device has claimed the lease since this
    /// one last wrote it, and a device displaced while it was working writes
    /// nothing. Returns nil,
    /// with nothing written, when the lease is not held (see
    /// `PrimaryLease.heartbeat(saving:)`); otherwise as `append(_:_:parents:at:nonce:)`,
    /// a retried nonce included.
    public func append(_ role: TurnRole, _ text: String, parents: [TurnRef], at: Date = Date(),
                       nonce: String = UUID().uuidString, renewing lease: PrimaryLease) async throws -> Turn? {
        try await append(role, text, parents: parents, at: at, nonce: nonce, exact: nil, renewing: lease)
    }

    private func append(_ role: TurnRole, _ text: String, parents: [TurnRef], at: Date, nonce: String,
                        exact: Int64?, renewing lease: PrimaryLease) async throws -> Turn? {
        do {
            return try await appended(role, text, parents: parents, at: at, nonce: nonce, exact: exact) { records in
                guard let saved = try await lease.heartbeat(saving: records) else { throw LeaseNotHeld() }
                return saved
            }
        } catch is LeaseNotHeld {
            return nil
        }
    }

    private struct LeaseNotHeld: Error {}

    private func appended(_ role: TurnRole, _ text: String, parents: [TurnRef], at: Date, nonce: String,
                          exact: Int64? = nil,
                          save: (@Sendable ([Record]) async throws -> [Record])?) async throws -> Turn {
        let device = self.device
        do {
            let record = try await appender.append(nonce: nonce, exact: exact, save: save) { sequence, nonce in
                Turn(ref: TurnRef(device: device, sequence: sequence), parents: parents,
                     role: role, text: text, at: at, nonce: nonce).record
            }
            guard let turn = Turn(record: record) else {
                throw TurnLogError.markerWithoutTurn(nonce: nonce)
            }
            return turn
        } catch SequenceError.contended(let device) {
            throw TurnLogError.sequenceContended(device)
        } catch SequenceError.markerWithoutRecord(let nonce) {
            throw TurnLogError.markerWithoutTurn(nonce: nonce)
        } catch SequenceError.taken(let sequence) {
            // A turn of this device the transcript does not hold: its heads are not the log's.
            throw TurnLogError.incompleteTranscript(missing: [TurnRef(device: device, sequence: sequence)], unreadable: [])
        }
    }

    /// Appends a turn continuing from the transcript's heads. Throws
    /// `incompleteTranscript` rather than continue from a read with holes,
    /// including a read that lacks this device's newest turn: before the
    /// parents are chosen the writer checks by ID, which is read-your-
    /// writes, whether the log holds turns of this device beyond what it
    /// knows, and then whether the transcript holds the newest of them.
    ///
    /// `justRead` says the transcript is a read made for this append, moments ago: the read has
    /// then already asked the log, by ID, for this writer's next record (`Transcript.free`), and
    /// the writer does not ask a second time. A record written there since is the save's to
    /// find, as it is whenever one lands between the check and the save: the append has to
    /// take the number the transcript was checked against, and when that number has gone, to
    /// another writer's record or to an append of this writer's made meanwhile, there is a
    /// turn of this device the transcript lacks, so the append throws `incompleteTranscript`
    /// with nothing written rather than continue from heads that are not the log's.
    public func append(_ role: TurnRole, _ text: String, continuing transcript: Transcript, at: Date = Date(),
                       nonce: String = UUID().uuidString, justRead: Bool = false) async throws -> Turn {
        let next = try await checkContinuable(transcript, justRead: justRead)
        return try await appended(role, text, parents: transcript.heads, at: at, nonce: nonce, exact: next, save: nil)
    }

    /// `append(_:_:continuing:at:nonce:)` in one atomic batch with a
    /// heartbeat of `lease`: nil, with nothing written, when the lease is not
    /// held. See `append(_:_:parents:at:nonce:renewing:)`.
    public func append(_ role: TurnRole, _ text: String, continuing transcript: Transcript, at: Date = Date(),
                       nonce: String = UUID().uuidString, justRead: Bool = false,
                       renewing lease: PrimaryLease) async throws -> Turn? {
        let next = try await checkContinuable(transcript, justRead: justRead)
        return try await append(role, text, parents: transcript.heads, at: at, nonce: nonce, exact: next, renewing: lease)
    }

    /// The sequence number the transcript was checked against: the one its append has to take.
    private func checkContinuable(_ transcript: Transcript, justRead: Bool = false) async throws -> Int64 {
        let asked = await nextRef
        if !(justRead && transcript.free.contains(asked)) { try await syncWithLog() }
        var missing = transcript.missing
        let next = await appender.nextSequence
        if next > 1 {
            let own = TurnRef(device: device, sequence: next - 1)
            if transcript[own] == nil, !transcript.precedes(own) { missing.insert(own) }
        }
        guard missing.isEmpty, transcript.unreadable.isEmpty else {
            Perf.mark("log.append.incomplete missing=\(missing.sorted().prefix(5).map(\.description).joined(separator: ",")) "
                + "of=\(missing.count) unreadable=\(transcript.unreadable.count)")
            throw TurnLogError.incompleteTranscript(missing: missing, unreadable: transcript.unreadable)
        }
        Perf.mark("log.append.checked")
        return next
    }

    /// Moves past any turn of this device the log already holds at or after
    /// the next sequence number, found by ID rather than by query.
    func syncWithLog() async throws {
        do {
            try await appender.syncWithStore()
        } catch SequenceError.contended(let device) {
            throw TurnLogError.sequenceContended(device)
        }
    }
}
