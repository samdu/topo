import Foundation
import Testing
import TopoCoreTesting
@testable import TopoCore

/// A store whose zone feed answers nothing until it is opened, and whose fetches are counted.
private final class Unwalked: ForwardingDatabase, @unchecked Sendable {
    let base: any RecordDatabase
    private let lock = NSLock()
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var feeds = 0, asked = 0, trips = 0
    init(_ base: any RecordDatabase) { self.base = base }

    var feedsAsked: Int { lock.withLock { feeds } }
    var idsAsked: Int { lock.withLock { asked } }
    var fetches: Int { lock.withLock { trips } }

    func open() {
        let resumed = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            opened = true
            defer { waiters = [] }
            return waiters
        }
        resumed.forEach { $0.resume() }
    }

    func fetch(_ ids: [RecordID], through base: any RecordDatabase) async throws -> [RecordID: Record] {
        lock.withLock { asked += ids.count; trips += 1 }
        #expect(ids.count <= 400)
        return try await base.fetch(ids)
    }

    func records(ofType type: String, through base: any RecordDatabase) async throws -> [Record] {
        lock.withLock { feeds += 1 }
        await withCheckedContinuation { continuation in
            let now = lock.withLock { () -> Bool in
                if !opened { waiters.append(continuation) }
                return opened
            }
            if now { continuation.resume() }
        }
        return try await base.records(ofType: type)
    }
}

@Suite struct TurnTailTests {
    private let db = InMemoryRecordDatabase()
    private let phone = DeviceID("phone"), hub = DeviceID("mac"), old = DeviceID("ios-old")
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func turn(_ device: DeviceID, _ sequence: Int64, _ role: TurnRole, parents: [TurnRef], minute: Double) -> Turn {
        Turn(ref: TurnRef(device: device, sequence: sequence), parents: parents, role: role, text: "\(device)/\(sequence)",
             at: start.addingTimeInterval(minute * 60))
    }

    /// `quiet` turns of a device long gone, then `talks` exchanges of the phone and the hub, a
    /// minute between turns; the hub's clock `behind` minutes slow. The last is the phone's.
    @discardableResult
    private func history(quiet: Int64 = 30, talks: Int64 = 300, behind: Double = 0) async throws -> TurnRef {
        var turns: [Turn] = []
        var last: [TurnRef] = []
        for n in 1...quiet {
            turns.append(turn(old, n, .person, parents: last, minute: Double(n) - 10_000))
            last = [turns.last!.ref]
        }
        for n in 1...talks {
            turns.append(turn(phone, n, .person, parents: last, minute: Double(n * 2)))
            last = [turns.last!.ref]
            guard n < talks else { break }
            turns.append(turn(hub, n, .assistant, parents: last, minute: Double(n * 2 + 1) - behind))
            last = [turns.last!.ref]
        }
        _ = try await db.save(turns.map(\.record))
        return last[0]
    }

    private func tail(_ limit: Int = 40, needed: @escaping TurnTail.Needed = { _ in [:] }) -> TurnTail {
        TurnTail(patience: .milliseconds(50), limit: limit, needed: needed)
    }

    /// The whole log, once the feed that was left behind has answered.
    private func eventuallyWhole(_ log: TurnLog) async throws -> Transcript {
        for _ in 0..<200 {
            let read = try await log.read()
            if read.before.isEmpty { return read }
            try await Task.sleep(for: .milliseconds(10))
        }
        return try await log.read()
    }

    @Test func aFeedThatDoesNotAnswerIsNotWaitedFor() async throws {
        let last = try await history()
        let store = Unwalked(db)
        defer { store.open() }
        let read = try await TurnLog(database: store, tail: tail()).read()
        #expect(read.isComplete)
        #expect(read.heads == [last])
        #expect(read.turns.count == 40)
        #expect(read.ordered.last?.ref == last)
        #expect(read.before == [phone: 280, hub: 279, old: 30])
        // A few hundred of 629 turns' worth of asking, and nothing like the log's length of it.
        #expect(store.idsAsked < 400)
    }

    @Test func aFeedThatAnswersIsTheWholeLog() async throws {
        try await history()
        let read = try await TurnLog(database: db, tail: TurnTail(patience: .seconds(30), limit: 40)).read()
        #expect(read.turns.count == 629)
        #expect(read.before.isEmpty)
    }

    @Test func aLaterReadFindsWhatWasSaidSinceAndAsksForNoSecondFeed() async throws {
        let last = try await history()
        let store = Unwalked(db)
        defer { store.open() }
        let log = TurnLog(database: store, tail: tail())
        _ = try await log.read()
        let asked = store.idsAsked
        _ = try await db.save([turn(hub, 300, .assistant, parents: [last], minute: 601).record])
        // And a device that never wrote before.
        let watch = DeviceID("watch")
        _ = try await db.save([turn(watch, 1, .person, parents: [TurnRef(device: hub, sequence: 300)], minute: 602).record])
        let read = try await log.read()
        #expect(read.isComplete)
        #expect(read.heads == [TurnRef(device: watch, sequence: 1)])
        #expect(store.feedsAsked == 1)
        #expect(store.idsAsked - asked < 60)
    }

    @Test func theWholeLogIsReadAgainOnceTheFeedHasBeenWalked() async throws {
        try await history()
        let store = Unwalked(db)
        let log = TurnLog(database: store, tail: tail())
        #expect(try await log.read().turns.count == 40)
        store.open()
        var read = try await log.read()
        for _ in 0..<200 where !read.before.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
            read = try await log.read()
        }
        #expect(read.before.isEmpty)
        #expect(read.turns.count == 629)
    }

    @Test func aTurnContinuedByASlowClockIsNoHead() async throws {
        let last = try await history(behind: 8)
        let store = Unwalked(db)
        defer { store.open() }
        for limit in 38...44 {
            let read = try await TurnLog(database: store, tail: tail(limit)).read()
            #expect(read.heads == [last])
            #expect(read.isComplete)
        }
    }

    @Test func theReadReachesBackToWhatIsNeeded() async throws {
        try await history()
        let store = Unwalked(db)
        defer { store.open() }
        let phone = phone, hub = hub
        let read = try await TurnLog(database: store, tail: tail(needed: { newest in
            #expect(newest[phone] == 300)
            return [phone: 200, hub: 270]
        })).read()
        #expect(read.isComplete)
        #expect(read.before[phone] == 199)
        #expect(read.before[hub] == 269)
        #expect(read[TurnRef(device: phone, sequence: 200)] != nil)
    }

    @Test func aGapInTheEndIsStillIncomplete() async throws {
        try await history()
        let gone = TurnRef(device: phone, sequence: 295)
        try await db.delete([Turn.recordID(for: gone)])
        let store = Unwalked(db)
        defer { store.open() }
        let read = try await TurnLog(database: store, tail: tail()).read()
        #expect(!read.isComplete)
        #expect(read.missing.contains(gone))
    }

    @Test func aTurnIsAppendedOverTheEndAlone() async throws {
        let last = try await history()
        let store = Unwalked(db)
        defer { store.open() }
        let log = TurnLog(database: store, tail: tail())
        let writer = try await log.writer(for: hub)
        let reply = try await writer.append(.assistant, "yes", continuing: try await log.read(), at: start.addingTimeInterval(601 * 60), justRead: true)
        #expect(reply.ref == TurnRef(device: hub, sequence: 300))
        #expect(reply.parents == [last])
        // One device's own newest turn older than the end is before it, and no hole.
        let quiet = try await log.writer(for: old)
        let back = try await quiet.append(.person, "back", continuing: try await log.read(), at: start.addingTimeInterval(602 * 60))
        #expect(back.ref == TurnRef(device: old, sequence: 31))
        #expect(back.parents == [reply.ref])
    }

    @Test func anEmptyLogAndAShortOneAreWhole() async throws {
        let store = Unwalked(db)
        defer { store.open() }
        let log = TurnLog(database: store, tail: tail())
        #expect(try await log.read().isEmpty)
        let last = try await history(quiet: 1, talks: 2)
        let read = try await log.read()
        #expect(read.turns.count == 4)
        #expect(read.heads == [last])
        #expect(read.isComplete)
    }

    /// Saved now and said long ago, or said and never seen by the others: nothing shows which, so
    /// the end is not taken for the whole of what waits, and the feed is.
    @Test func anOldLastTurnNobodyContinuesIsNotPassedOver() async throws {
        let last = try await history()
        let late = turn(old, 31, .person, parents: [TurnRef(device: old, sequence: 30)], minute: -9000)
        _ = try await db.save([late.record])
        let zone = Unwalked(db)
        let log = TurnLog(database: zone, tail: tail())
        let read = try await log.read()
        #expect(!read.isComplete)
        #expect(read.missing == [late.ref])
        #expect(read[last] != nil)
        zone.open()
        #expect(try await eventuallyWhole(log).heads == [late.ref, last].sorted())
        // Continued since, it holds nothing up.
        _ = try await db.save([turn(hub, 300, .assistant, parents: [last, late.ref].sorted(), minute: 601).record])
        let unwalked = Unwalked(db)
        defer { unwalked.open() }
        let again = try await TurnLog(database: unwalked, tail: tail()).read()
        #expect(again.isComplete)
        #expect(again.heads == [TurnRef(device: hub, sequence: 300)])
    }

    /// A screen reads the end again with every turn, and keeps what it has: the turns of the first
    /// read are in every one after it. A mind, which reads only to answer, moves on.
    @Test(arguments: [true, false]) func aReadUntilWholeLosesNoneOfWhatItGave(untilWhole: Bool) async throws {
        var last = try await history()
        let zone = Unwalked(db)
        defer { zone.open() }
        let log = TurnLog(database: zone, tail: TurnTail(patience: .milliseconds(50), limit: 40, untilWhole: untilWhole))
        let first = try await log.read()
        #expect(first.turns.count == 40)
        for n in Int64(0)..<5 {
            let asked = turn(phone, 301 + n, .person, parents: [last], minute: 700 + Double(n))
            let reply = turn(hub, 300 + n, .assistant, parents: [asked.ref], minute: 700.5 + Double(n))
            _ = try await db.save([asked.record, reply.record])
            last = reply.ref
            let read = try await log.read()
            #expect(read.isComplete)
            #expect(read.heads == [last])
            #expect(read.turns.count == (untilWhole ? 42 + Int(n) * 2 : 40))
            #expect(!untilWhole || Set(first.turns.keys).isSubset(of: read.turns.keys))
        }
    }

    /// A phone's words are said once over what it read, so a read that is not sure is waited past:
    /// until a turn settles it, or the feed is in.
    @Test(arguments: [true, false]) func aReadUntilWholeIsNotAnsweredWithAnUnsureEnd(settled: Bool) async throws {
        let last = try await history()
        let late = turn(old, 31, .person, parents: [TurnRef(device: old, sequence: 30)], minute: -9000)
        _ = try await db.save([late.record])
        let zone = Unwalked(db)
        defer { zone.open() }
        let log = TurnLog(database: zone, tail: TurnTail(patience: .milliseconds(50), limit: 40, untilWhole: true))
        let answered = Flag()
        let reading = Task {
            defer { _ = answered.set() }
            return try await log.read()
        }
        try await Task.sleep(for: .milliseconds(600))
        #expect(!answered.isSet)
        if settled {
            let reply = turn(hub, 300, .assistant, parents: [last, late.ref].sorted(), minute: 601)
            _ = try await db.save([reply.record])
            let read = try await reading.value
            #expect(read.isComplete)
            #expect(read.heads == [reply.ref])
            #expect(read.turns.count < 100)
        } else {
            zone.open()
            let read = try await reading.value
            #expect(read.isComplete)
            #expect(read.heads == [late.ref, last].sorted())
            #expect(read.turns.count == 630)
        }
    }

    /// A reply of a device whose clock is a month behind is after what it answers all the same.
    @Test func aReplyDatedLongBeforeWhatItAnswersIsTheHead() async throws {
        let last = try await history()
        let reply = turn(hub, 300, .assistant, parents: [last], minute: -40_000)
        _ = try await db.save([reply.record])
        let store = Unwalked(db)
        defer { store.open() }
        let read = try await TurnLog(database: store, tail: tail()).read()
        #expect(read.isComplete)
        #expect(read.heads == [reply.ref])
    }

    /// A device whose clock is a month behind continued the phone's last turn, and then wrote a
    /// thousand more: its clock puts them all before that turn, and is not believed.
    @Test func aTurnContinuedByAClockAMonthBehindIsNoHead() async throws {
        let asked = TurnRef(device: phone, sequence: 1)
        var turns: [Turn] = []
        for n in 1...Int64(1007) {
            var parents = n == 1 ? [] : [TurnRef(device: hub, sequence: n - 1)]
            if n == 7 { parents.append(asked) }
            turns.append(turn(hub, n, .assistant, parents: parents.sorted(), minute: Double(n) - 45_000))
        }
        turns.append(turn(phone, 1, .person, parents: [TurnRef(device: hub, sequence: 6)], minute: 0))
        _ = try await db.save(turns.map(\.record))
        let store = Unwalked(db)
        let log = TurnLog(database: store, tail: tail())
        let read = try await log.read()
        #expect(!read.isComplete)
        #expect(read.missing.contains(asked))
        store.open()
        #expect(try await eventuallyWhole(log).heads == [TurnRef(device: hub, sequence: 1007)])
    }

    /// A clock an hour behind puts the replies outside the window; they are read all the same.
    @Test func repliesAnHourBehindAreReadUntilEveryTurnIsSettled() async throws {
        let last = try await history(behind: 60)
        for limit in 38...44 {
            let store = Unwalked(db)
            defer { store.open() }
            let read = try await TurnLog(database: store, tail: tail(limit)).read()
            #expect(read.isComplete)
            #expect(read.heads == [last])
        }
    }

    /// Typed while the phone was answering the one before: the answer continues that one alone,
    /// and what was typed waits though its device has written since.
    @Test func aTurnItsOwnDeviceWrotePastIsStillAHead() async throws {
        let last = try await history()
        let typed = turn(phone, 301, .person, parents: [last], minute: 601)
        let answer = turn(phone, 302, .assistant, parents: [last], minute: 602)
        _ = try await db.save([typed.record, answer.record])
        let store = Unwalked(db)
        defer { store.open() }
        let read = try await TurnLog(database: store, tail: tail()).read()
        #expect(read.isComplete)
        #expect(read.heads == [typed.ref, answer.ref])
    }

    /// The same with the phone's clock set back, which puts both long before the window.
    @Test func aTurnItsOwnDeviceWrotePastIsAHeadWithItsClockSetBack() async throws {
        let last = try await history()
        let typed = turn(phone, 301, .person, parents: [last], minute: -40_000)
        let answer = turn(phone, 302, .assistant, parents: [last], minute: -39_999)
        _ = try await db.save([typed.record, answer.record])
        let store = Unwalked(db)
        defer { store.open() }
        let read = try await TurnLog(database: store, tail: tail()).read()
        #expect(read.isComplete)
        #expect(read.heads == [typed.ref, answer.ref])
    }

    /// A read of the end that says it is complete has the heads the whole log has, whatever the
    /// clocks said, whoever was offline and whatever was answered out of turn.
    /// One batch at a time: many at once keep the pool's threads from tests that go by the clock.
    @Test(.serialized, arguments: 0..<4) func aCompleteEndHasTheWholeLogsHeads(batch: Int) async throws {
        var complete = 0
        for seed in (batch * 25)..<(batch * 25 + 25) {
            var chance = Chance(seed: UInt64(seed))
            let turns = madeUp(&chance)
            let db = InMemoryRecordDatabase()
            for start in stride(from: 0, to: turns.count, by: 200) {
                _ = try await db.save(turns[start..<min(start + 200, turns.count)].map(\.record))
            }
            let store = Unwalked(db)
            defer { store.open() }
            let limit = [5, 20, 45].randomElement(using: &chance)!
            let read = try await TurnLog(database: store, tail: TurnTail(patience: .milliseconds(1), limit: limit)).read()
            guard read.isComplete else { continue }
            complete += 1
            let whole = Transcript(turns: turns)
            #expect(read.heads == whole.heads, "seed \(seed)")
        }
        // Most are: a read that gave up on every log would hold the rest of this for nothing.
        #expect(complete > 15)
    }

    /// Every device here has only ever read the end of the log, as a hub or a phone with no copy
    /// has, and some write from a read made a while ago. What each writes over is still all that
    /// was unanswered where it read, so a read of the end after it has the heads the whole log has.
    @Test(.serialized, arguments: 0..<4) func logsWrittenFromShortReadsAreSettledLikeAnyOther(batch: Int) async throws {
        var complete = 0, wrote = 0
        for seed in (batch * 25)..<(batch * 25 + 25) {
            var chance = Chance(seed: UInt64(1000 + seed))
            let db = InMemoryRecordDatabase()
            let store = Unwalked(db)
            defer { store.open() }
            let limit = chance.one(of: [3, 5, 20])
            func short() -> TurnLog { TurnLog(database: store, tail: TurnTail(patience: .milliseconds(1), limit: limit)) }
            let devices = (0..<chance.one(of: [2, 3, 5])).map { DeviceID("d\($0)") }
            var logs: [DeviceID: TurnLog] = [:], writers: [DeviceID: TurnWriter] = [:]
            var known: [DeviceID: Transcript] = [:], clock: [DeviceID: Double] = [:]
            for device in devices {
                let log = short()
                logs[device] = log
                writers[device] = try await log.writer(for: device)
                clock[device] = chance.one(of: [0, 0, -60, 30, -40_000])
            }
            for minute in 0..<80 {
                let device = chance.one(of: devices)
                if known[device] == nil || !chance.happens(0.2) { known[device] = try await logs[device]!.read() }
                let role: TurnRole = chance.happens(0.6) ? .person : .assistant
                let at = start.addingTimeInterval((Double(minute) + clock[device]!) * 60)
                do {
                    _ = try await writers[device]!.append(role, "turn \(minute)", continuing: known[device]!, at: at)
                    wrote += 1
                } catch TurnLogError.incompleteTranscript { continue }
            }
            let read = try await short().read()
            guard read.isComplete else { continue }
            complete += 1
            let whole = Transcript(turns: try await db.records(ofType: Turn.recordType).compactMap(Turn.init(record:)))
            #expect(whole.isComplete)
            #expect(read.heads == whole.heads, "seed \(seed)")
        }
        // Most are written and read: a rule that refused them all would hold the rest for nothing.
        #expect(complete > 10)
        #expect(wrote > 1000)
    }

    /// Numbers that come out the same for a seed (splitmix64).
    private struct Chance: RandomNumberGenerator {
        var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func happens(_ share: Double) -> Bool { Double.random(in: 0..<1, using: &self) < share }
        mutating func one<T>(of some: [T]) -> T { some.randomElement(using: &self)! }
    }

    /// A log written by a few devices as the app writes one: a person's turn continues the heads its
    /// device knew, a reply those or the one turn it answers. Their clocks are off or set back, some
    /// are away for a month, some write without having seen the others, and some turns are saved
    /// long after they were said.
    private func madeUp(_ chance: inout Chance) -> [Turn] {
        let devices = (0..<chance.one(of: [2, 3, 4, 6])).map { DeviceID("d\($0)") }
        let offsets: [Double] = chance.happens(0.3) ? [0] : [0, 0, 0, -8, -60, 30, -40_000, 40_000]
        var clock: [DeviceID: Double] = [:]
        for device in devices { clock[device] = chance.one(of: offsets) }
        let stale: Double = chance.one(of: [0, 0.02, 0.2])
        var all: [Turn] = [], known: [DeviceID: Set<TurnRef>] = [:], wrote: [DeviceID: Int64] = [:]
        var minute = 0.0, active = devices
        var parents: [TurnRef: [TurnRef]] = [:]
        func heads(_ device: DeviceID) -> [TurnRef] {
            let seen = known[device, default: []]
            return seen.subtracting(seen.flatMap { parents[$0] ?? [] }).sorted()
        }
        func put(_ device: DeviceID, _ role: TurnRole, _ after: [TurnRef], late: Double = 0) -> TurnRef {
            wrote[device, default: 0] += 1
            let new = turn(device, wrote[device]!, role, parents: after, minute: minute + clock[device]! - late)
            all.append(new)
            parents[new.ref] = after
            known[device, default: []].insert(new.ref)
            return new.ref
        }
        for _ in 0..<chance.one(of: [30, 120, 300]) {
            minute += chance.one(of: [0.0, 1, 1, 10])
            if chance.happens(0.01) {
                minute += 43_200
                let count = Int.random(in: 1...devices.count, using: &chance)
                active = Array(devices.shuffled(using: &chance).prefix(count))
            }
            let device = chance.one(of: active)
            if !chance.happens(stale) { known[device] = Set(all.map(\.ref)) }
            if chance.happens(0.5) {
                let late: Double = chance.happens(0.2) ? chance.one(of: [60, 14_400]) : 0
                let asked = put(device, .person, heads(device), late: late)
                if chance.happens(0.5) {
                    // Sometimes more is typed while the first is being answered.
                    if chance.happens(0.2) { _ = put(device, .person, heads(device)) }
                    _ = put(device, .assistant, [asked])
                }
            } else {
                _ = put(device, .assistant, heads(device))
            }
            if chance.happens(0.02) { clock[device]! += chance.one(of: [-120.0, 120, -14_400]) }
        }
        return all
    }

    /// Fifteen devices over years: two that answer, one after the other, and thirteen that ask,
    /// each in its turn. Every one gone quiet was continued, and finding that out is a few requests.
    @Test func yearsOfDevicesAreSettledInAFewRequests() async throws {
        var turns: [Turn] = [], last: [TurnRef] = [], wrote: [DeviceID: Int64] = [:], minute = -2_000_000.0
        func say(_ device: DeviceID, _ role: TurnRole) {
            wrote[device, default: 0] += 1
            minute += 2
            turns.append(turn(device, wrote[device]!, role, parents: last, minute: minute))
            last = [turns.last!.ref]
        }
        for (n, talks) in [583, 15, 700, 6, 58, 12, 4, 161, 181, 8, 4, 2, 17].enumerated() {
            for _ in 0..<talks {
                say(DeviceID("ios-\(n)"), .person)
                say(DeviceID(n < 8 ? "mac-a" : "mac-b"), .assistant)
            }
            minute += 3000
        }
        _ = try await db.save(turns.map(\.record))
        let store = Unwalked(db)
        defer { store.open() }
        let read = try await TurnLog(database: store, tail: tail()).read()
        #expect(read.isComplete)
        #expect(read.heads == last)
        #expect(read.turns.count == 40)
        #expect(store.idsAsked < 1000)
        #expect(store.fetches < 15)
    }

    /// Where the others' runs are held from before it, it is known to be a head, and is one.
    @Test func anOldLastTurnIsAHeadWhereNothingCouldContinueIt() async throws {
        let left = turn(old, 1, .person, parents: [], minute: -9000)
        var turns = [left]
        for n in 1...Int64(50) {
            turns.append(turn(phone, n, .person, parents: n == 1 ? [] : [TurnRef(device: phone, sequence: n - 1)], minute: Double(n)))
        }
        _ = try await db.save(turns.map(\.record))
        let store = Unwalked(db)
        defer { store.open() }
        let read = try await TurnLog(database: store, tail: tail()).read()
        #expect(read.isComplete)
        #expect(read.heads == [left.ref, TurnRef(device: phone, sequence: 50)].sorted())
    }

    /// A thousand turns said at one moment, and the last of another device that the first of them
    /// continues: no more than the reach is read of them, whoever needs what.
    @Test(arguments: [false, true]) func aDenseRunIsReadNoFurtherThanTheReach(needed: Bool) async throws {
        var turns = [turn(old, 1, .person, parents: [], minute: 0)]
        for n in 1...Int64(1000) { turns.append(turn(phone, n, .person, parents: [turns.last!.ref], minute: 0)) }
        _ = try await db.save(turns.map(\.record))
        let zone = Unwalked(db)
        defer { zone.open() }
        let phone = self.phone
        let end = TurnTail(patience: .milliseconds(50), limit: 40, needed: { _ in needed ? [phone: 1] : [:] })
        let read = try await TurnLog(database: zone, tail: end).read()
        #expect(read.isComplete)
        #expect(read.turns.count == 401)
        #expect(read.before[phone] == 600)
        #expect(read.heads == [TurnRef(device: phone, sequence: 1000)])
        #expect(zone.idsAsked < 700)
    }

    @Test func aFeedThatComesBeforeItsEndIsTaken() async throws {
        /// The feed answers after the patience, and no query ever does while it has not.
        final class SlowEnd: ForwardingDatabase, @unchecked Sendable {
            let base: any RecordDatabase
            init(_ base: any RecordDatabase) { self.base = base }
            func query(_ query: RecordQuery, through base: any RecordDatabase) async throws -> [Record] {
                try await Task.sleep(for: .seconds(60))
                return try await base.query(query)
            }
            func records(ofType type: String, through base: any RecordDatabase) async throws -> [Record] {
                try await Task.sleep(for: .milliseconds(300))
                return try await base.records(ofType: type)
            }
        }
        try await history()
        let read = try await TurnLog(database: SlowEnd(db), tail: tail()).read()
        #expect(read.turns.count == 629)
    }

    @Test func aReadUntilWholeWaitsForTheFeedEverAfter() async throws {
        try await history()
        /// The first feed answers at once and every later one after the patience.
        final class Slowing: ForwardingDatabase, @unchecked Sendable {
            let base: any RecordDatabase
            private let lock = NSLock()
            private var asked = 0
            init(_ base: any RecordDatabase) { self.base = base }
            func records(ofType type: String, through base: any RecordDatabase) async throws -> [Record] {
                if lock.withLock({ asked += 1; return asked > 1 }) { try await Task.sleep(for: .milliseconds(1500)) }
                return try await base.records(ofType: type)
            }
        }
        let log = TurnLog(database: Slowing(db), tail: TurnTail(patience: .seconds(1), limit: 40, untilWhole: true))
        #expect(try await log.read().turns.count == 629)
        #expect(try await log.read().turns.count == 629)
        // A sign-out begins again: the log may be another account's.
        await log.forget()
        #expect(try await log.read().turns.count == 40)
    }

    @Test func aFeedThatFailsIsAFailure() async throws {
        struct Down: ForwardingDatabase {
            let base: any RecordDatabase
            func records(ofType type: String, through base: any RecordDatabase) async throws -> [Record] {
                throw RecordDatabaseError.unavailable(underlying: CancellationError())
            }
        }
        await #expect(throws: RecordDatabaseError.self) {
            _ = try await TurnLog(database: Down(base: db), tail: TurnTail(patience: .seconds(30), limit: 40)).read()
        }
    }
}
