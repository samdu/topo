import Foundation

/// The recent end of the log, read by ID while the zone's change feed is still being walked.
///
/// The feed answers nothing until it has been walked to its end, which for a Mac with no kept
/// copy (`ZoneMirror`) is the whole of the zone: minutes, for a long history. A mind needs only
/// the log's end: the turns its conversation has not been told, or the last few for a new one. So
/// a feed that has not answered within `patience` is left to finish behind, and the log is
/// answered from here until it has.
///
/// How the end is found, with no index the log does not already have and no record of its own:
/// every device's sequence starts at 1 and has no gaps, so a query for `sequence` 1 names every
/// device that ever wrote, and each one's newest turn is found by fetching IDs, widening then
/// narrowing. The turns are then fetched backwards from there. A turn never changes once written,
/// so what one read fetched the next keeps, and asks only for what is newer.
///
/// What it answers is a `Transcript` that says how much of each device's run lies before it
/// (`Transcript.before`), and is complete when it holds everything after and every device's last
/// turn is known to have been continued or not: one said long ago, or saved long after it was
/// said, that no turn is found to continue is reported missing, and the feed is waited for.
public actor TurnTail {
    /// Given each device's newest sequence number, the first of its turns the reader still needs,
    /// for a device it needs anything of. The tail reaches back to it, within `reach`.
    public typealias Needed = @Sendable (_ newest: [DeviceID: Int64]) async -> [DeviceID: Int64]

    /// Two seconds: a feed read from a kept token answers in under half of one.
    public static let standardPatience: Duration = .seconds(2)
    /// The most turns of one device a read goes back, whatever is needed and however close together
    /// they were said.
    static let reach: Int64 = 400
    /// How long before the tail's first turn every device is read to, so a turn at the tail's
    /// edge is seen to be continued though the clock of the device that continued it runs behind.
    static let overlap: TimeInterval = 600
    /// IDs in one fetch; CloudKit refuses more than 400.
    static let batch = 200
    /// Turns fetched at a time going back over one device's run.
    static let step: Int64 = 25

    private let patience: Duration
    private let limit: Int
    private let untilWhole: Bool
    private let needed: Needed
    /// The whole log has been read since the start or the last `forget`.
    private var whole = false
    /// Feeds past their patience and not yet answered.
    private var overdue = 0
    /// What the last read reached, for the next to go on from.
    private var kept = Reached()
    /// With `untilWhole`, the first turn of each device the last read gave: the next begins no later,
    /// so a screen loses none from its top as turns are added at its end.
    private var given: [DeviceID: Int64] = [:]
    /// Moved by `forget`: a read begun before it keeps nothing after.
    private var epoch = 0
    private var reading: Task<Transcript, any Error>?

    /// `limit` is how many of the log's last turns are read at the least. With `untilWhole`, once
    /// the whole log has been read every later read waits for the feed, which by then asks only
    /// for what changed: for a screen, whose transcript would otherwise lose its beginning
    /// whenever the link is slow. And a read of the end that is not sure of what waits is not
    /// answered with: a person's words are said over it once, and would be refused (`sure`).
    public init(patience: Duration = TurnTail.standardPatience, limit: Int, untilWhole: Bool = false, needed: @escaping Needed = { _ in [:] }) {
        self.patience = patience
        self.limit = limit
        self.untilWhole = untilWhole
        self.needed = needed
    }

    /// The whole log as `feed` has it when that answers within `patience`, and the log's end
    /// otherwise. While a feed is overdue no other is asked for: reads of the zone go one at a
    /// time, so another would only wait behind it.
    func read(_ database: any RecordDatabase, feed: @escaping @Sendable () async throws -> Transcript) async throws -> Transcript {
        if untilWhole, whole { return try await feed() }
        let asked = epoch
        guard overdue == 0 else { return try await sure(try await end(database).value, database, asked: asked, feed: feed) }
        let feeding = Task { () -> Result<Transcript, any Error> in
            do { return .success(try await feed()) } catch { return .failure(error) }
        }
        let first = FirstAnswer()
        let timer = Task { [patience] in
            do { try await Task.sleep(for: patience) } catch { return }
            first.give(nil)
        }
        Task { first.give(await feeding.value) }
        if let answer = await first.answer() {
            timer.cancel()
            return try took(answer, asked: asked).get()
        }
        overdue += 1
        Perf.mark("log.tail.begin")
        // The feed is still listened for: on a slow link it can come before its end does.
        let either = FirstAnswer()
        let end = self.end(database)
        Task {
            let answer = await feeding.value
            self.overdue -= 1
            Perf.mark("log.tail.end")
            if case .success = self.took(answer, asked: asked) { either.give(answer) }
        }
        Task { either.give(await end.result) }
        let answer = await either.answer()
        end.cancel()
        guard let answer else { throw CancellationError() }
        return try await sure(try answer.get(), database, asked: asked, feed: feed)
    }

    /// `read`, or, where a reader waits for a complete one (`untilWhole`) and it is not, the first
    /// that is: the end read again, since a turn since can have settled it, or the feed's, whatever
    /// that says.
    private func sure(_ read: Transcript, _ database: any RecordDatabase, asked: Int,
                      feed: @escaping @Sendable () async throws -> Transcript) async throws -> Transcript {
        guard untilWhole else { return read }
        var read = read
        while !read.isComplete {
            // The feed is looked for five times as often as the end is read: that costs no request.
            for _ in 0..<5 where !whole && overdue > 0 { try await Task.sleep(for: patience) }
            if whole { return try await self.read(database, feed: feed) }
            // Signed out while it waited: the log may be another account's.
            guard asked == epoch else { throw CancellationError() }
            // The feed failed: it is asked for again.
            if overdue == 0 { return try await self.read(database, feed: feed) }
            read = try await end(database).value
        }
        return read
    }

    /// The feed's answer to a read begun at `asked`: the whole log, after which what was kept of
    /// its end is not needed.
    private func took(_ answer: Result<Transcript, any Error>, asked: Int) -> Result<Transcript, any Error> {
        if case .success = answer, asked == epoch {
            kept = Reached()
            epoch += 1
            whole = true
        }
        return answer
    }

    /// The log's end, read after any read of it already under way: two at once would each ask for
    /// what the other is about to have.
    private func end(_ database: any RecordDatabase) -> Task<Transcript, any Error> {
        let previous = reading
        let read = Task {
            _ = await previous?.result
            return try await self.tail(database)
        }
        reading = read
        return read
    }

    /// Nothing read is kept: a sign-out, after which the log may be another account's.
    func forget() {
        epoch += 1
        kept = Reached()
        given = [:]
        whole = false
    }

    private func tail(_ database: any RecordDatabase) async throws -> Transcript {
        let began = ContinuousClock.now, epoch = self.epoch
        // A copy: what this read reaches is its own until it ends, whatever is forgotten meanwhile.
        var reached = kept
        // A device's first turn is asked for on every read: one that has just begun to write is
        // found as soon as the index has it.
        let firsts = try await database.query(RecordQuery(type: Turn.recordType, filters: [.init("sequence", .equals, .int(1))]))
        var found = reached.newest
        // When each device began, which a last turn's continuation is looked for by.
        for turn in firsts.compactMap(Turn.init(record:)) { reached.held[turn.ref] = turn }
        for ref in firsts.compactMap({ Turn.ref(ofRecordNamed: $0.id.name) }) where found[ref.device] == nil {
            found[ref.device] = 1
        }
        while true {
            try await reached.findNewest(from: found, database)
            // A turn may continue one of a device the index does not show yet.
            let unknown = Set(reached.held.values.flatMap(\.parents)).filter { reached.newest[$0.device] == nil && $0.sequence >= 1 }
            guard !unknown.isEmpty else { break }
            let there = try await reached.fetch(Array(unknown), database)
            guard !there.isEmpty else { break }
            found = reached.newest
            for ref in there.keys { found[ref.device] = max(found[ref.device] ?? 0, ref.sequence) }
        }
        let reaching = await needed(reached.newest).merging(given, uniquingKeysWith: min)
        let transcript = try await reached.window(of: limit, reaching: reaching, database)
        if epoch == self.epoch {
            kept = reached
            if untilWhole { given = transcript.before.mapValues { $0 + 1 } }
        }
        let ms = (ContinuousClock.now - began) / Duration.milliseconds(1)
        Perf.mark("log.tail.read turns=\(transcript.turns.count) devices=\(reached.newest.count) ms=\(Int(ms))")
        return transcript
    }
}

/// The turns a read of the log's end has fetched, and how far.
private struct Reached: Sendable {
    /// Each device's last turn.
    var newest: [DeviceID: Int64] = [:]
    /// The lowest sequence number fetched of each device; everything from it to `newest` was.
    var low: [DeviceID: Int64] = [:]
    var held: [TurnRef: Turn] = [:]

    /// The records there are of `refs`, each kept if it is a turn.
    mutating func fetch(_ refs: [TurnRef], _ database: any RecordDatabase) async throws -> [TurnRef: Record] {
        var out: [TurnRef: Record] = [:]
        for start in stride(from: 0, to: refs.count, by: TurnTail.batch) {
            try Task.checkCancellation()
            let some = refs[start..<min(start + TurnTail.batch, refs.count)]
            let there = try await database.fetch(some.map(Turn.recordID(for:)))
            for ref in some {
                guard let record = there[Turn.recordID(for: ref)] else { continue }
                out[ref] = record
                if let turn = Turn(record: record) { held[ref] = turn }
            }
        }
        return out
    }

    /// Moves `newest` to each device's last turn, from one it is known to have.
    mutating func findNewest(from known: [DeviceID: Int64], _ database: any RecordDatabase) async throws {
        /// A turn there is, and the lowest number found to have none.
        var spans: [DeviceID: (there: Int64, none: Int64?)] = known.mapValues { ($0, nil) }
        while true {
            var asks: [TurnRef] = []
            for (device, span) in spans {
                let points: [Int64]
                if let none = span.none {
                    let gap = none - span.there
                    points = gap <= 1 ? [] : gap <= 17 ? Array((span.there + 1)..<none)
                        : (1...16).map { span.there + gap * $0 / 17 }
                } else {
                    // One met before has most likely written little since.
                    let powers = newest[device] == nil ? 15 : 2
                    points = (0...powers).map { span.there + (Int64(1) << $0) }
                }
                asks += points.map { TurnRef(device: device, sequence: $0) }
            }
            guard !asks.isEmpty else { break }
            let there = try await fetch(asks, database)
            for (device, refs) in Dictionary(grouping: asks, by: \.device) {
                guard var span = spans[device] else { continue }
                for ref in refs {
                    if there[ref] != nil { span.there = max(span.there, ref.sequence) }
                }
                for ref in refs where there[ref] == nil && ref.sequence > span.there {
                    span.none = min(span.none ?? .max, ref.sequence)
                }
                spans[device] = span
            }
        }
        // What was fetched on the way is no run, so a device's begins again at its newest turn
        // unless the run already held can be carried on to it.
        var gaps: [TurnRef] = []
        for (device, span) in spans {
            let from = low[device] == nil ? span.there : (newest[device] ?? span.there) + 1
            if from <= span.there {
                gaps += (from...span.there).map { TurnRef(device: device, sequence: $0) }.filter { held[$0] == nil }
            }
        }
        _ = try await fetch(gaps, database)
        for (device, span) in spans {
            newest[device] = span.there
            if low[device] == nil { low[device] = span.there }
        }
    }

    /// Every turn held of each device's run.
    private var run: [Turn] {
        held.values.filter { $0.ref.sequence >= low[$0.ref.device] ?? .max }
    }

    /// The first of a device's turns a read may go back to.
    private func cap(_ device: DeviceID) -> Int64 { max(1, (newest[device] ?? 1) - TurnTail.reach + 1) }

    /// When the first readable turn of the run read of a device was said.
    private func edge(_ device: DeviceID) -> Date {
        (low[device]!...newest[device]!).firstNonNil { held[TurnRef(device: device, sequence: $0)]?.at } ?? .distantFuture
    }

    /// What is known of which turns nobody has continued.
    private struct Ends {
        /// Turns every turn not held was written before, so none can name them.
        var heads: Set<TurnRef> = []
        /// Turns one not held might continue, and turns not held that may be heads themselves.
        var unsure: Set<TurnRef> = []
        /// How many of each device's turns are known to have been continued, by a turn held or not.
        var settled: [DeviceID: Int64] = [:]
    }

    /// Settles every turn there is, held or not, by what the turns say of each other and never by a
    /// clock. A person's turn continues every head its writer knew (`TurnWriter.append`'s
    /// `continuing:`), so all that was written before one has been continued; what is left of each
    /// device is read, and each turn of it no turn continues is looked at by itself. `firsts` is
    /// where the read's window begins, and says only how far it is worth reading for an answer.
    private mutating func ends(from firsts: [DeviceID: Int64], _ database: any RecordDatabase) async throws -> Ends {
        var looked: [(Turn, [DeviceID])] = []
        for turn in uncontinuedLasts { looked.append((turn, hiding(from: turn))) }
        try await lookForContinuations(of: looked, database)
        while true {
            let runs = Dictionary(grouping: held.values, by: \.ref.device)
            var ends = Ends()
            ends.settled = written(before: held.values.filter { $0.role == .person }.flatMap { turn in
                turn.parents + [TurnRef(device: turn.ref.device, sequence: turn.ref.sequence - 1)]
            }, in: runs)
            var further: [DeviceID: Int64] = [:]
            func read(_ device: DeviceID, backTo sequence: Int64) {
                guard let low = low[device], low > cap(device) else { return }
                further[device] = min(further[device] ?? .max, max(cap(device), sequence, low - TurnTail.step))
            }
            for (device, low) in low where low - 1 > ends.settled[device] ?? 0 {
                ends.unsure.insert(TurnRef(device: device, sequence: low - 1))
                read(device, backTo: (ends.settled[device] ?? 0) + 1)
            }
            let continued = Set(held.values.flatMap(\.parents))
            // Whether an old turn is in doubt: the read then waits for the feed, and reads no further.
            var waits = false
            for (device, last) in newest {
                let first = max(low[device]!, (ends.settled[device] ?? 0) + 1)
                guard first <= last else { continue }
                for sequence in first...last {
                    let ref = TurnRef(device: device, sequence: sequence)
                    guard held[ref] != nil, !continued.contains(ref) else { continue }
                    let known = written(before: [ref], in: runs)
                    let hidden = low.filter { $0.value - 1 > known[$0.key] ?? 0 }.map(\.key)
                    guard !hidden.isEmpty else { ends.heads.insert(ref); continue }
                    ends.unsure.insert(ref)
                    guard sequence >= firsts[device] ?? .max else { waits = true; continue }
                    for other in hidden { read(other, backTo: (known[other] ?? 0) + 1) }
                }
            }
            guard !waits, !further.isEmpty else { return ends }
            let asks = further.flatMap { device, to in (to..<low[device]!).map { TurnRef(device: device, sequence: $0) } }
            _ = try await fetch(asks.filter { held[$0] == nil }, database)
            low.merge(further) { min($0, $1) }
        }
    }

    /// Each device's last turn that no turn held continues.
    private var uncontinuedLasts: [Turn] {
        let continued = Set(held.values.flatMap(\.parents))
        return newest.compactMap { held[TurnRef(device: $0.key, sequence: $0.value)] }.filter { !continued.contains($0.ref) }
    }

    /// How many of each device's turns were written by the time the last of `refs` was, those
    /// included, as far as the turns held say: what each one continues came before it, and so did
    /// every turn of its device numbered below it.
    private func written(before refs: [TurnRef], in runs: [DeviceID: [Turn]]) -> [DeviceID: Int64] {
        var known: [DeviceID: Int64] = [:]
        var todo = refs
        while let ref = todo.popLast() {
            let from = known[ref.device] ?? 0
            guard ref.sequence > from else { continue }
            known[ref.device] = ref.sequence
            for earlier in runs[ref.device] ?? [] where earlier.ref.sequence > from && earlier.ref.sequence <= ref.sequence {
                todo += earlier.parents
            }
        }
        return known
    }

    /// When to look for what continues `turn` from: after it was said, and after what it continues
    /// was, which says so for a device whose clock is behind.
    private func since(_ turn: Turn) -> Date {
        turn.parents.compactMap { held[$0]?.at }.reduce(turn.at, max)
    }

    /// The other devices to look in for what continues `turn`: those whose clocks put turns not
    /// read after it.
    private func hiding(from turn: Turn) -> [DeviceID] {
        low.filter { $0.key != turn.ref.device && $0.value > 1 && edge($0.key) >= since(turn).addingTimeInterval(-TurnTail.overlap) }.map(\.key)
    }

    /// Fetches, of each device named beside a turn, the turns around the first it wrote once that
    /// turn had been said: a device continues what it has read at the next turn it writes.
    private mutating func lookForContinuations(of turns: [(Turn, [DeviceID])], _ database: any RecordDatabase) async throws {
        // The device's last turn known to be from before, and its first known to be from after.
        var spans: [(turn: TurnRef, device: DeviceID, at: Date, before: Int64, after: Int64)] = []
        for (turn, devices) in turns {
            for device in devices { spans.append((turn.ref, device, since(turn), 0, newest[device]! + 1)) }
        }
        while true {
            var asks: Set<TurnRef> = []
            for index in spans.indices {
                let span = spans[index], gap = span.after - span.before
                guard gap > 1 else { continue }
                let points: [Int64] = gap <= 17 ? Array((span.before + 1)..<span.after) : (0...16).map { max(1, span.before + gap * $0 / 17) }
                let refs = points.map { TurnRef(device: span.device, sequence: $0) }
                asks.formUnion(refs.filter { held[$0] == nil })
            }
            _ = try await fetch(Array(asks), database)
            var narrowed = false
            for index in spans.indices {
                let was = spans[index]
                for (ref, turn) in held where ref.device == was.device {
                    if turn.at < was.at { spans[index].before = max(spans[index].before, ref.sequence) }
                    else { spans[index].after = min(spans[index].after, ref.sequence) }
                }
                // A clock set back: what is before is judged by the first turn from after.
                spans[index].before = min(spans[index].before, spans[index].after - 1)
                narrowed = narrowed || spans[index] != was
            }
            guard narrowed else { break }
            // One found continued on the way is settled, wherever else it might have been.
            let open = Set(uncontinuedLasts.map(\.ref))
            spans.removeAll { !open.contains($0.turn) }
        }
        let around = Set(spans.flatMap { span in
            (max(1, span.after - 4)..<max(1, min(newest[span.device]! + 1, span.after + 12))).map { TurnRef(device: span.device, sequence: $0) }
        })
        _ = try await fetch(around.filter { held[$0] == nil }, database)
    }

    /// The turns from the last `limit` on, and from what `needed` names, read back to there.
    mutating func window(of limit: Int, reaching needed: [DeviceID: Int64], _ database: any RecordDatabase) async throws -> Transcript {
        let floors = needed.reduce(into: [DeviceID: Int64]()) { out, item in
            guard let newest = newest[item.key] else { return }
            out[item.key] = min(newest + 1, max(item.value, cap(item.key)))
        }
        var since = Date.distantPast
        while true {
            let times = run.map(\.at).sorted(by: >)
            since = times.count >= limit ? times[limit - 1] : .distantPast
            var further: Set<DeviceID> = []
            var short: [(device: DeviceID, at: Date)] = []
            for (device, low) in low where low > cap(device) {
                if let floor = floors[device], low > floor { further.insert(device) }
                let edge = self.edge(device)
                if edge >= since.addingTimeInterval(-TurnTail.overlap) { short.append((device, edge)) }
            }
            // The most recent two at a time, which are the ones talking: each step moves `since`
            // on, past devices long quiet.
            further.formUnion(short.sorted { $0.at > $1.at }.prefix(2).map(\.device))
            let asks = further.flatMap { device in
                (max(cap(device), low[device]! - TurnTail.step)..<low[device]!).map { TurnRef(device: device, sequence: $0) }
            }
            guard !asks.isEmpty else { break }
            _ = try await fetch(asks.filter { held[$0] == nil }, database)
            for ref in asks { low[ref.device] = min(low[ref.device]!, ref.sequence) }
        }
        var firsts: [DeviceID: Int64] = [:]
        for (device, last) in newest {
            // The run's end said since then, whole: one whose newest turn is older has none of it.
            var first = last + 1
            while first > max(low[device]!, cap(device)), (held[TurnRef(device: device, sequence: first - 1)]?.at ?? .distantFuture) >= since { first -= 1 }
            firsts[device] = min(first, floors[device] ?? first)
        }
        let ends = try await self.ends(from: firsts, database)
        var before: [DeviceID: Int64] = [:]
        var missing = ends.unsure
        var turns: [Turn] = []
        for (device, last) in newest {
            // A turn nobody has continued is the log's end too, however long ago it was said.
            let first = ends.heads.filter { $0.device == device }.map(\.sequence).reduce(firsts[device]!, min)
            before[device] = first - 1
            guard first <= last else { continue }
            for sequence in first...last {
                let ref = TurnRef(device: device, sequence: sequence)
                if let turn = held[ref] { turns.append(turn) } else { missing.insert(ref) }
            }
        }
        let settled = turns.map(\.ref).filter { $0.sequence <= ends.settled[$0.device] ?? 0 }
        return Transcript(turns: turns, missing: missing, before: before,
                          continued: Set(held.values.flatMap(\.parents)).union(settled))
    }
}

extension ClosedRange<Int64> {
    fileprivate func firstNonNil<Found>(_ find: (Int64) -> Found?) -> Found? {
        for value in self { if let found = find(value) { return found } }
        return nil
    }
}

/// The first of the answers it is given, handed to the one that waits for it.
private final class FirstAnswer: @unchecked Sendable {
    typealias Answer = Result<Transcript, any Error>?
    private let lock = NSLock()
    private var given: Answer?
    private var waiting: CheckedContinuation<Answer, Never>?

    func give(_ answer: Answer) {
        let resumed = lock.withLock { () -> CheckedContinuation<Answer, Never>? in
            guard given == nil else { return nil }
            given = .some(answer)
            defer { waiting = nil }
            return waiting
        }
        resumed?.resume(returning: answer)
    }

    /// The first answer, or a cancellation of the task that waits for it.
    func answer() async -> Answer {
        await withTaskCancellationHandler { await wait() } onCancel: { give(.failure(CancellationError())) }
    }

    private func wait() async -> Answer {
        await withCheckedContinuation { continuation in
            let now = lock.withLock { () -> Answer? in
                if given == nil { waiting = continuation }
                return given
            }
            if let now { continuation.resume(returning: now) }
        }
    }
}
