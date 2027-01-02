import Foundation
import Testing
import TopoCore
import TopoCoreTesting
import os

@Suite struct TurnLogTests {
    let db = InMemoryRecordDatabase()
    var log: TurnLog { TurnLog(database: db) }
    let t0 = Date(timeIntervalSince1970: 1_000_000)

    @Test func sequencesAreGaplessPerDeviceAndRecordsAreNamedByRef() async throws {
        let w = try await log.writer(for: phone)
        let a = try await w.append(.person, "hi", parents: [], at: t0)
        let b = try await w.append(.assistant, "hello", parents: [a.ref], at: t0 + 1)
        #expect(a.ref == .ref("phone", 1))
        #expect(b.ref == .ref("phone", 2))
        #expect(await db.current(Turn.recordID(for: b.ref)) != nil)
        #expect(Turn.recordID(for: b.ref).name == "turn/phone/2")

        let again = try await log.writer(for: phone)
        #expect(await again.nextRef == .ref("phone", 3))
    }

    @Test func turnRoundTripsThroughItsRecord() async throws {
        let w = try await log.writer(for: hub)
        let turn = try await w.append(.assistant, "x", parents: [.ref("phone", 1), .ref("watch", 4)], at: t0)
        let read = try await log.read()
        #expect(read[turn.ref] == turn)
        #expect(Turn(record: Record(type: Turn.recordType, id: RecordID("bad"))) == nil)
    }

    @Test func twoDevicesNeverOverwriteEachOther() async throws {
        let p = try await log.writer(for: phone)
        let h = try await log.writer(for: hub)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<20 {
                group.addTask { _ = try await p.append(.person, "p\(i)", parents: [], at: t0) }
                group.addTask { _ = try await h.append(.assistant, "h\(i)", parents: [], at: t0) }
            }
            try await group.waitForAll()
        }
        let writes = await db.writes
        #expect(writes.filter { $0.type == Turn.recordType }.count == 40)
        #expect(Set(writes.map(\.id)).count == writes.count)
        let phoneTurns = try await log.read(device: phone, after: 0)
        #expect(phoneTurns.map(\.ref.sequence) == Array(1...20))
        #expect(try await log.read(device: hub, after: 17).map(\.ref.sequence) == [18, 19, 20])
    }

    @Test func twoWritersForOneDeviceTakeDistinctSequences() async throws {
        let first = try await log.writer(for: phone)
        let second = try await log.writer(for: phone)
        let a = try await first.append(.person, "a", parents: [], at: t0)
        let b = try await second.append(.person, "b", parents: [a.ref], at: t0)
        let c = try await first.append(.person, "c", parents: [b.ref], at: t0)
        #expect([a.ref, b.ref, c.ref] == [.ref("phone", 1), .ref("phone", 2), .ref("phone", 3)])
        #expect(await db.turnWrites == 3)
        #expect(await db.current(Turn.recordID(for: b.ref)).flatMap(Turn.init(record:))?.text == "b")
    }

    @Test func offlineBranchesReadAsAForkAndTheNextTurnJoinsThem() async throws {
        let p = try await log.writer(for: phone)
        let h = try await log.writer(for: hub)
        let root = try await p.append(.person, "start", parents: [], at: t0)
        let reply = try await h.append(.assistant, "ok", parents: [root.ref], at: t0 + 1)

        // Both devices continue from `reply` without seeing each other.
        let onPhone = try await p.append(.person, "phone says", parents: [reply.ref], at: t0 + 10)
        let onHub1 = try await h.append(.assistant, "hub says", parents: [reply.ref], at: t0 + 11)
        let onHub2 = try await h.append(.assistant, "hub says more", parents: [onHub1.ref], at: t0 + 12)

        let forked = try await log.read()
        #expect(forked.isForked)
        #expect(forked.heads == [onHub2.ref, onPhone.ref])
        #expect(forked.exclusive(to: onPhone.ref) == [onPhone])
        #expect(forked.exclusive(to: onHub2.ref) == [onHub1, onHub2])
        #expect(forked.ordered.map(\.text) == ["start", "ok", "phone says", "hub says", "hub says more"])

        let joined = try await h.append(.assistant, "carrying on", continuing: forked, at: t0 + 20)
        #expect(Set(joined.parents) == Set([onPhone.ref, onHub2.ref]))
        let after = try await log.read()
        #expect(!after.isForked)
        #expect(after.heads == [joined.ref])
        #expect(after.exclusive(to: joined.ref).count == after.turns.count)
    }

    @Test func anAppendRenewingTheLeaseWritesNothingOnceDisplaced() async throws {
        let w = try await log.writer(for: hub)
        let ticker = Ticker()
        let mine = PrimaryLease(database: db, device: hub, endpoint: nil, probe: StubProbe.allAlive, sleep: ticker.sleep)
        _ = try await mine.acquire()
        let a = try #require(try await w.append(.person, "hi", parents: [], at: t0, renewing: mine))
        #expect(try await log.read().ordered == [a])

        let taker = PrimaryLease(database: db, device: phone, endpoint: nil, probe: StubProbe.allDead, sleep: ticker.sleep)
        _ = try await taker.acquire()
        #expect(try await w.append(.assistant, "too late", parents: [a.ref], at: t0 + 1, renewing: mine) == nil)
        #expect(try await log.read().ordered == [a])
        #expect(await w.nextRef == .ref("hub", 2))
        #expect(!(await mine.isPrimary()))
    }

    @Test func emptyLogHasNoHeads() async throws {
        let t = try await log.read()
        #expect(t.isEmpty && t.heads.isEmpty && !t.isForked)
    }
}

@Suite struct IncompleteTranscriptTests {
    let db = InMemoryRecordDatabase()
    var log: TurnLog { TurnLog(database: db) }

    @Test func danglingParentIsReportedAndDoesNotTrap() async throws {
        let child = Turn(ref: .ref("phone", 2), parents: [.ref("phone", 1)], role: .person, text: "child", at: tA)
        let t = Transcript(turns: [child])
        #expect(t.heads == [child.ref])
        #expect(t.missing == [.ref("phone", 1)])
        #expect(!t.isComplete)
        #expect(t.ancestry(of: child.ref) == [child.ref])
        #expect(t.exclusive(to: child.ref).map(\.text) == ["child"])
    }

    @Test func malformedRecordIsReportedByTheRefItsNameCarries() async throws {
        var bad = turnRecord(device: "phone", seq: 1, parents: [])
        bad["role"] = .string("narrator")
        _ = try await db.save(bad)
        _ = try await db.save(turnRecord(device: "phone", seq: 2, parents: ["phone/1"]))
        _ = try await db.save(Record(type: Turn.recordType, id: RecordID("junk")))
        let t = try await log.read()
        #expect(t.turns.count == 1)
        #expect(t.missing == [.ref("phone", 1)])
        #expect(t.unreadable == [RecordID("junk")])
        #expect(t.exclusive(to: t.heads[0]).count == 1)
    }

    @Test func aRecordWhoseFieldsNameAnotherRefCannotStandInForIt() async throws {
        _ = try await db.save(turnRecord(device: "hub", seq: 1, parents: []))
        var impostor = turnRecord(device: "hub", seq: 1, parents: [])
        impostor.id = Turn.recordID(for: .ref("phone", 1))
        impostor["text"] = .string("not the hub's turn")
        _ = try await db.save(impostor)
        let t = try await log.read()
        #expect(t.turns[.ref("hub", 1)]?.text != "not the hub's turn")
        #expect(t.missing == [.ref("phone", 1)])
        #expect(Turn(record: impostor) == nil)
    }

    @Test func parentNotYetVisibleToTheQueryIsMissing() async throws {
        _ = try await db.save(turnRecord(device: "phone", seq: 2, parents: ["hub/1"]))
        let t = try await log.read()
        #expect(t.missing == [.ref("hub", 1), .ref("phone", 1)])
        #expect(t.exclusive(to: t.heads[0]).count == 1)
    }

    @Test func missingMiddleTurnIsNotAForkAndCannotBeContinuedFrom() async throws {
        _ = try await db.save(turnRecord(device: "phone", seq: 1, parents: []))
        var bad = turnRecord(device: "phone", seq: 2, parents: ["phone/1"])
        bad["role"] = .string("narrator")
        _ = try await db.save(bad)
        _ = try await db.save(turnRecord(device: "phone", seq: 3, parents: ["phone/2"]))

        let t = try await log.read()
        #expect(t.heads == [.ref("phone", 1), .ref("phone", 3)])
        #expect(!t.isComplete)
        let w = try await log.writer(for: hub)
        await #expect(throws: TurnLogError.self) {
            _ = try await w.append(.assistant, "carrying on", continuing: t, at: tA + 100)
        }
        #expect(await db.turnWrites == 3)
    }

    @Test func absentParentsFieldReadsAsARoot() async throws {
        var root = turnRecord(device: "phone", seq: 1, parents: [])
        root.fields.removeValue(forKey: "parents")
        _ = try await db.save(root)
        let t = try await log.read()
        #expect(t.isComplete)
        #expect(t[.ref("phone", 1)]?.parents == [])
    }

    @Test func nonPositiveSequencesDoNotTrapTheReader() async throws {
        let zero = Turn(ref: .ref("phone", 0), parents: [], role: .person, text: "zero", at: tA)
        let t = Transcript(turns: [zero])
        #expect(t.turns.count == 1)
        #expect(t.missing.isEmpty)

        _ = try await db.save(turnRecord(device: "phone", seq: -1, parents: []))
        _ = try await db.save(turnRecord(device: "phone", seq: 0, parents: []))
        _ = try await db.save(turnRecord(device: "phone", seq: 1, parents: []))
        let read = try await log.read()
        #expect(read.turns.count == 1)
        #expect(read.missing.isEmpty)
        #expect(Set(read.unreadable) == [RecordID("turn/phone/-1"), RecordID("turn/phone/0")])
        #expect(!read.isComplete)
        let w = try await log.writer(for: phone)
        #expect(await w.nextRef.sequence == 2)
    }

    @Test func oneUnreadableRecordKeepsBlockingContinuingUntilRepaired() async throws {
        _ = try await db.save(turnRecord(device: "phone", seq: 1, parents: []))
        var bad = turnRecord(device: "phone", seq: 2, parents: ["phone/1"])
        bad["role"] = .string("narrator")
        _ = try await db.save(bad)
        let w = try await log.writer(for: phone)
        _ = try await w.append(.person, "three", parents: [.ref("phone", 1)], at: tA + 1)
        var blocked = 0
        for _ in 0..<3 {
            let t = try await log.read()
            do { _ = try await w.append(.person, "next", continuing: t, at: tA + 2) } catch { blocked += 1 }
        }
        #expect(blocked == 3)
        // The plain append is the way on: name the heads by hand.
        let t = try await log.read()
        _ = try await w.append(.person, "next", parents: t.heads, at: tA + 2)
    }

    @Test func aQueryThatHidesTheNewestTurnIsIncomplete() async throws {
        let stale = StaleTailDatabase(inner: db)
        let fresh = TurnLog(database: db)
        let p = try await fresh.writer(for: phone)
        let h = try await fresh.writer(for: hub)
        let root = try await p.append(.person, "start", parents: [], at: tA)
        let reply = try await h.append(.assistant, "ok", parents: [root.ref], at: tA + 1)
        let more = try await p.append(.person, "more", parents: [reply.ref], at: tA + 2)
        let newest = try await h.append(.assistant, "and", parents: [more.ref], at: tA + 3)

        // The stale index shows only phone/1 and hub/1, which look complete
        // and unforked; the probe past each device's last seen turn finds
        // phone/2 and hub/2.
        let t = try await TurnLog(database: stale).read()
        #expect(Set(t.turns.keys) == [root.ref, reply.ref])
        #expect(t.missing == [more.ref, newest.ref])
        #expect(!t.isComplete)
        let w = try await TurnLog(database: stale).writer(for: watch)
        await #expect(throws: TurnLogError.self) {
            _ = try await w.append(.assistant, "fork", continuing: t, at: tA + 3)
        }
        #expect(await db.turnWrites == 4)

        // The same log through a caught-up index reads complete.
        let caughtUp = try await fresh.read()
        #expect(caughtUp.isComplete)
        #expect(caughtUp.heads == [newest.ref])
    }

    @Test func aRestartedWriterOnAFullyStaleIndexFindsItsOwnTurnsAndRefusesToFork() async throws {
        let fresh = TurnLog(database: db)
        let p = try await fresh.writer(for: phone)
        let h = try await fresh.writer(for: hub)
        let one = try await p.append(.person, "one", parents: [], at: tA)
        let two = try await h.append(.assistant, "two", parents: [one.ref], at: tA + 1)
        let three = try await p.append(.person, "three", parents: [two.ref], at: tA + 2)

        // Restart against an index that returns nothing.
        let blind = TurnLog(database: BlindQueryDatabase(inner: db))
        let again = try await blind.writer(for: phone)
        #expect(await again.nextRef == .ref("phone", 3))
        let empty = try await blind.read()
        #expect(empty.isEmpty && empty.isComplete)
        await #expect(throws: TurnLogError.self) {
            _ = try await again.append(.person, "four", continuing: empty, at: tA + 3)
        }
        #expect(await db.turnWrites == 3)

        // Against an index that hides only the newest turn of each device.
        let stale = TurnLog(database: StaleTailDatabase(inner: db))
        let partial = try await stale.read()
        #expect(partial.missing == [three.ref])      // hub/1 is hidden with nothing of the hub's to probe past
        let w = try await stale.writer(for: phone)
        #expect(await w.nextRef == .ref("phone", 3))
        await #expect(throws: TurnLogError.self) {
            _ = try await w.append(.person, "four", continuing: partial, at: tA + 3)
        }

        // A caught-up read carries on from the real head.
        let four = try await again.append(.person, "four", continuing: try await fresh.read(), at: tA + 3)
        #expect(four.ref == .ref("phone", 3))
        #expect(four.parents == [three.ref])
    }

    @Test func aWriterWillNotContinueFromAReadThatLacksItsOwnNewestTurn() async throws {
        let log = TurnLog(database: db)
        let p = try await log.writer(for: phone)
        _ = try await p.append(.person, "one", parents: [], at: tA)
        let before = try await log.read()
        _ = try await p.append(.person, "two", parents: before.heads, at: tA + 1)
        await #expect(throws: TurnLogError.self) {
            _ = try await p.append(.person, "three", continuing: before, at: tA + 2)
        }
        #expect(await db.turnWrites == 2)
        _ = try await p.append(.person, "three", continuing: try await log.read(), at: tA + 2)
        #expect(await db.turnWrites == 3)
    }

    @Test func exclusiveForTheOnlyHeadIsTheWholeLog() async throws {
        let root = Turn(ref: .ref("phone", 1), parents: [], role: .person, text: "root", at: tA)
        let child = Turn(ref: .ref("phone", 2), parents: [root.ref], role: .assistant, text: "child", at: tA + 1)
        let t = Transcript(turns: [root, child])
        #expect(t.exclusive(to: t.heads[0]).map(\.text) == ["root", "child"])
    }

    /// Nothing writes a cycle, but a damaged record can name one, and its turns are still turns
    /// somebody wrote: each is drawn once, after every turn that places, oldest first.
    @Test func turnsInAParentCycleAreOrderedOnceAfterTheRest() async throws {
        let root = Turn(ref: .ref("phone", 1), parents: [], role: .person, text: "root", at: tA)
        let a = Turn(ref: .ref("phone", 2), parents: [.ref("phone", 3)], role: .assistant, text: "a", at: tA + 1)
        let b = Turn(ref: .ref("phone", 3), parents: [.ref("phone", 2)], role: .person, text: "b", at: tA + 2)
        let t = Transcript(turns: [b, root, a])
        #expect(t.ordered.map(\.text) == ["root", "a", "b"])
    }

    /// The cycle goes after the rest even when the rest is younger: the end is the cycle's place,
    /// not a slot in one sort by time.
    @Test func aParentCycleOlderThanTheRestStillGoesAfterIt() async throws {
        let root = Turn(ref: .ref("phone", 1), parents: [], role: .person, text: "root", at: tA + 3)
        let a = Turn(ref: .ref("phone", 2), parents: [.ref("phone", 3)], role: .assistant, text: "a", at: tA + 1)
        let b = Turn(ref: .ref("phone", 3), parents: [.ref("phone", 2)], role: .person, text: "b", at: tA + 2)
        let t = Transcript(turns: [b, root, a])
        #expect(t.ordered.map(\.text) == ["root", "a", "b"])
    }

    /// Two turns of a cycle written at the same moment are ordered by their refs.
    @Test func turnsOfACycleWrittenAtOneMomentAreOrderedByRef() async throws {
        let root = Turn(ref: .ref("phone", 1), parents: [], role: .person, text: "root", at: tA)
        let a = Turn(ref: .ref("phone", 2), parents: [.ref("phone", 3)], role: .assistant, text: "a", at: tA + 1)
        let b = Turn(ref: .ref("phone", 3), parents: [.ref("phone", 2)], role: .person, text: "b", at: tA + 1)
        for turns in [[b, root, a], [a, root, b], [root, b, a]] {
            #expect(Transcript(turns: turns).ordered.map(\.ref) == [root.ref, a.ref, b.ref])
        }
    }
}

@Suite struct TurnWriterRecoveryTests {
    @Test func aJustReadTranscriptIsNotAskedForTheWritersNextRecordAgain() async throws {
        let db = CountingFetchDatabase(inner: InMemoryRecordDatabase())
        let log = TurnLog(database: db)
        let w = try await log.writer(for: phone)
        let first = try await w.append(.person, "one", parents: [], at: tA)
        let read = try await log.read()
        #expect(read.free == [.ref("phone", 2)])

        var before = db.fetches
        _ = try await w.append(.assistant, "two", continuing: read, at: tA + 1, justRead: true)
        #expect(db.fetches == before)

        // A transcript held for longer is checked against the log as it stands.
        let later = try await log.read()
        before = db.fetches
        let third = try await w.append(.person, "three", continuing: later, at: tA + 2)
        #expect(db.fetches == before + 1)
        #expect(third.parents == [.ref("phone", 2)])
        #expect(first.ref == .ref("phone", 1))
    }

    @Test func aJustReadTranscriptLackingTheWritersNewestTurnIsStillRefused() async throws {
        let inner = InMemoryRecordDatabase()
        let log = TurnLog(database: inner)
        let w = try await log.writer(for: phone)
        _ = try await w.append(.person, "one", parents: [], at: tA)
        let stale = try await log.read()
        _ = try await w.append(.person, "two", parents: stale.heads, at: tA + 1)
        await #expect(throws: TurnLogError.self) {
            _ = try await w.append(.person, "three", continuing: stale, at: tA + 2, justRead: true)
        }
    }

    @Test func aRecordWrittenSinceAJustReadTranscriptRefusesTheAppendUntilItIsRead() async throws {
        let inner = InMemoryRecordDatabase()
        let log = TurnLog(database: inner)
        let w = try await log.writer(for: phone)
        _ = try await w.append(.person, "one", parents: [], at: tA)
        let read = try await log.read()
        // Another writer for this device lands on the sequence the read found free.
        _ = try await inner.save(turnRecord(device: "phone", seq: 2, parents: ["phone/1"]))
        do {
            _ = try await w.append(.person, "mine", continuing: read, at: tA + 1, nonce: "n", justRead: true)
            Issue.record("expected the stale transcript to be refused")
        } catch TurnLogError.incompleteTranscript(let missing, _) {
            #expect(missing == [.ref("phone", 2)])
        }
        #expect(try await log.read().ordered.map(\.ref) == [.ref("phone", 1), .ref("phone", 2)])
        // Read again, the same append continues from the turn that landed.
        let mine = try await w.append(.person, "mine", continuing: try await log.read(), at: tA + 1, nonce: "n", justRead: true)
        #expect(mine.ref == .ref("phone", 3))
        #expect(mine.parents == [.ref("phone", 2)])
    }

    @Test func twoAppendsContinuingTheSameTranscriptAtOnceDoNotForkTheLog() async throws {
        let inner = InMemoryRecordDatabase()
        let log = TurnLog(database: inner)
        let w = try await log.writer(for: phone)
        _ = try await w.append(.person, "one", parents: [], at: tA)
        let read = try await log.read()
        // Both pass the check before either saves: the first save is held until the second
        // append has been checked and is waiting behind it.
        let held = AsyncStream<Void>.makeStream()
        let entered = AsyncStream<Void>.makeStream()
        await inner.setBeforeSave { _ in
            await inner.setBeforeSave(nil)
            entered.continuation.yield()
            for await _ in held.stream { break }
        }
        let first = Task { try await w.append(.person, "a", continuing: read, at: tA + 1, nonce: "a", justRead: true) }
        for await _ in entered.stream { break }
        let second = Task { try await w.append(.person, "b", continuing: read, at: tA + 2, nonce: "b", justRead: true) }
        for _ in 0..<1000 { await Task.yield() }
        held.continuation.yield()
        #expect(try await first.value.ref == .ref("phone", 2))
        do {
            _ = try await second.value
            Issue.record("expected the second append to be refused")
        } catch TurnLogError.incompleteTranscript(let missing, _) {
            #expect(missing == [.ref("phone", 2)])
        }
        let again = try await w.append(.person, "b", continuing: try await log.read(), at: tA + 2, nonce: "b", justRead: true)
        #expect(again.ref == .ref("phone", 3))
        #expect(again.parents == [.ref("phone", 2)])
    }

    /// A check of the log beside a save that has landed and not been answered finds the save's own
    /// record. Mutant: the append then counts one on from where the check left the number.
    @Test func aCheckBesideASaveThatLandedStepsOverNoNumber() async throws {
        let inner = InMemoryRecordDatabase()
        let gate = HoldingDatabase(inner)
        let log = TurnLog(database: gate)
        let w = try await log.writer(for: hub)
        let one = try await w.append(.person, "one", parents: [], at: tA)
        let read = try await log.read()

        gate.holdNextSave(landing: true)
        let saving = Task { try await w.append(.assistant, "two", continuing: read, at: tA + 1, justRead: true) }
        #expect(await eventually { gate.holding })
        // The inbox's append, over a read from before the save: its check finds turn 2 there.
        await #expect(throws: TurnLogError.self) {
            _ = try await w.append(.person, "inbox", continuing: read, at: tA + 2)
        }
        gate.release()
        #expect(try await saving.value.ref == .ref("hub", 2))
        #expect(await w.nextRef == .ref("hub", 3))

        let three = try await w.append(.person, "inbox", continuing: try await log.read(), at: tA + 2)
        #expect(three.ref == .ref("hub", 3))
        let whole = try await log.read()
        #expect(whole.isComplete)
        #expect(whole.ordered.map(\.ref) == [one.ref, .ref("hub", 2), .ref("hub", 3)])
    }

    /// The log a skipped number left, as the phone meets it: refused until the device that skipped
    /// it starts a writer again, and then whole for everyone. Mutant: the hole not filled.
    @Test func aSkippedNumberIsFilledByItsOwnDevicesNextWriterAndTheLogGoesOn() async throws {
        let db = InMemoryRecordDatabase()
        let log = TurnLog(database: db)
        for (seq, parents) in [(Int64(1), []), (2, ["hub/1"]), (4, ["hub/2"])] {
            var record = turnRecord(device: "hub", seq: seq, parents: parents)
            record["role"] = .string("assistant")
            _ = try await db.save(record)
        }
        let p = try await log.writer(for: phone)
        do {
            _ = try await p.append(.person, "stuck", continuing: try await log.read(), at: tA + 9, nonce: "n", justRead: true)
            Issue.record("expected the log with a hole to be refused")
        } catch TurnLogError.incompleteTranscript(let missing, _) {
            #expect(missing == [.ref("hub", 3)])
        }

        let h = try await log.writer(for: hub)
        #expect(await h.nextRef == .ref("hub", 5))
        let healed = try await log.read()
        #expect(healed.isComplete)
        #expect(healed[.ref("hub", 3)]?.text == TurnLog.holeText)
        #expect(healed[.ref("hub", 3)]?.parents == [.ref("hub", 2)])
        // The phone's waiting words go under the nonce they had, and join the fill to the rest.
        let said = try await p.append(.person, "stuck", continuing: healed, at: tA + 9, nonce: "n", justRead: true)
        #expect(Set(said.parents) == [.ref("hub", 3), .ref("hub", 4)])
        #expect(try await log.read().heads == [said.ref])

        // A writer started again finds nothing to fill.
        let before = await db.writes.count
        _ = try await log.writer(for: hub)
        #expect(await db.writes.count == before)
    }

    /// The hub's inbox speaks as the person: a fill after such a turn leaves it waiting for its
    /// reply. Mutant: the fill continues whatever comes before it.
    @Test func aFillAfterAPersonsTurnIsNotItsReply() async throws {
        let db = InMemoryRecordDatabase()
        let log = TurnLog(database: db)
        for (seq, role) in [(Int64(1), "assistant"), (2, "person"), (5, "assistant")] {
            var record = turnRecord(device: "hub", seq: seq, parents: seq == 1 ? [] : ["hub/1"])
            record["role"] = .string(role)
            _ = try await db.save(record)
        }
        _ = try await log.writer(for: hub)
        let healed = try await log.read()
        #expect(healed.isComplete)
        #expect(healed[.ref("hub", 3)]?.parents == [])
        #expect(healed[.ref("hub", 4)]?.parents == [.ref("hub", 3)])
        #expect(healed.heads.contains(.ref("hub", 2)))
    }

    /// The turns past the hole can be the ones the query's index has not caught up with. Mutant:
    /// only the number after the query's last asked for by ID, which the hole answers as free.
    @Test func aHoleBeforeTurnsTheQueryLacksIsFilled() async throws {
        let db = InMemoryRecordDatabase()
        for (seq, parents) in [(Int64(1), []), (2, ["hub/1"]), (4, ["hub/2"]), (6, ["hub/4"])] {
            var record = turnRecord(device: "hub", seq: seq, parents: parents)
            record["role"] = .string("assistant")
            _ = try await db.save(record)
        }
        let behind = TurnLog(database: Hiding(db, [.ref("hub", 4), .ref("hub", 6)]))
        let h = try await behind.writer(for: hub)
        #expect(await h.nextRef == .ref("hub", 7))
        let healed = try await TurnLog(database: db).read()
        #expect(healed.isComplete)
        #expect(healed[.ref("hub", 3)]?.parents == [.ref("hub", 2)])
        // The turn before this one is known by ID alone, and the fill continues it all the same.
        #expect(healed[.ref("hub", 5)]?.parents == [.ref("hub", 4)])
    }

    /// A turn the query's index has not caught up with is there by ID, and one that does not parse
    /// is somebody's: neither is a hole. Mutant: what the query lacks filled without asking by ID.
    @Test func onlyANumberNoRecordHasIsFilled() async throws {
        let db = InMemoryRecordDatabase()
        _ = try await db.save(turnRecord(device: "hub", seq: 1, parents: []))
        var bad = turnRecord(device: "hub", seq: 2, parents: ["hub/1"])
        bad["role"] = .string("narrator")
        _ = try await db.save(bad)
        for seq in Int64(3)...5 { _ = try await db.save(turnRecord(device: "hub", seq: seq, parents: ["hub/\(seq - 1)"])) }
        // A save over a record that is there is refused, and a refused save writes nothing either:
        // what is counted is the saves asked for.
        let asked = CountingSaves(Hiding(db, [.ref("hub", 4)]))
        _ = try await TurnLog(database: asked).writer(for: hub)
        #expect(asked.saves == 0)
        #expect(try await TurnLog(database: db).read().missing == [.ref("hub", 2)])
    }

    @Test func coldQueryIndexIsCorrectedByIDBeforeTheFirstAppend() async throws {
        let inner = InMemoryRecordDatabase()
        for i in Int64(1)...5 { _ = try await inner.save(turnRecord(device: "phone", seq: i, parents: [])) }
        let w = try await TurnLog(database: BlindQueryDatabase(inner: inner)).writer(for: phone)
        #expect(await w.nextRef.sequence == 6)
        let t = try await w.append(.person, "found", parents: [], at: tA)
        #expect(t.ref.sequence == 6)
        #expect(await inner.turnWrites == 6)
    }

    @Test func manyTakenSequencesAreSkippedInOneAppend() async throws {
        let inner = InMemoryRecordDatabase()
        for i in Int64(1)...40 { _ = try await inner.save(turnRecord(device: "phone", seq: i, parents: [])) }
        let w = try await TurnLog(database: BlindQueryDatabase(inner: inner)).writer(for: phone)
        #expect(try await w.append(.person, "x", parents: [], at: tA).ref.sequence == 41)
    }

    @Test func lostAcknowledgementRetriedWithTheSameNonceDoesNotDuplicateTheTurn() async throws {
        let inner = InMemoryRecordDatabase()
        let log = TurnLog(database: FlakyOnceDatabase(inner: inner))
        let w = try await log.writer(for: phone)
        let nonce = UUID().uuidString
        await #expect(throws: RecordDatabaseError.self) {
            _ = try await w.append(.person, "hello", parents: [], at: tA, nonce: nonce)
        }
        let retried = try await w.append(.person, "hello", parents: [], at: tA, nonce: nonce)
        #expect(retried.ref.sequence == 1)
        #expect(retried.nonce == nonce)
        let turns = try await log.read(device: phone, after: 0)
        #expect(turns.map(\.text) == ["hello"])
        #expect(await w.nextRef.sequence == 2)
    }

    @Test func lostAcknowledgementRetriedAfterOtherAppendsDoesNotDuplicateTheTurn() async throws {
        let inner = InMemoryRecordDatabase()
        let log = TurnLog(database: FlakyOnceDatabase(inner: inner))
        let w = try await log.writer(for: phone)
        let nonce = UUID().uuidString
        await #expect(throws: RecordDatabaseError.self) {
            _ = try await w.append(.person, "hello", parents: [], at: tA, nonce: nonce)
        }
        let b = try await w.append(.person, "meanwhile", parents: [], at: tA + 1)
        #expect(b.ref.sequence == 2)
        let retried = try await w.append(.person, "hello", parents: [], at: tA, nonce: nonce)
        #expect(retried.ref.sequence == 1)
        #expect(try await log.read(device: phone, after: 0).map(\.text) == ["hello", "meanwhile"])
        #expect(await inner.turnWrites == 2)
        #expect(await w.nextRef.sequence == 3)
    }

    @Test func aRecoveryFetchThatFailsLeavesTheQuestionOpenForTheNextRetry() async throws {
        let inner = InMemoryRecordDatabase()
        let link = LossyLinkDatabase(inner: inner)
        let log = TurnLog(database: link)
        let w = try await log.writer(for: phone)
        let nonce = UUID().uuidString
        link.commitButDropNextSaveAck()
        await #expect(throws: RecordDatabaseError.self) {
            _ = try await w.append(.person, "hello", parents: [], at: tA, nonce: nonce)
        }
        link.dropNextFetch()
        await #expect(throws: RecordDatabaseError.self) {
            _ = try await w.append(.person, "hello", parents: [], at: tA, nonce: nonce)
        }
        let b = try await w.append(.person, "meanwhile", parents: [], at: tA + 1)
        #expect(b.ref.sequence == 2)
        let retried = try await w.append(.person, "hello", parents: [], at: tA, nonce: nonce)
        #expect(retried.ref.sequence == 1)
        #expect(try await log.read(device: phone, after: 0).map(\.text) == ["hello", "meanwhile"])
        #expect(await inner.turnWrites == 2)
    }

    @Test func lostAcknowledgementRetriedAfterARelaunchDoesNotDuplicateTheTurn() async throws {
        let inner = InMemoryRecordDatabase()
        let log = TurnLog(database: FlakyOnceDatabase(inner: inner))
        let first = try await log.writer(for: phone)
        let nonce = UUID().uuidString
        await #expect(throws: RecordDatabaseError.self) {
            _ = try await first.append(.person, "hello", parents: [], at: tA, nonce: nonce)
        }
        // The app relaunches: a fresh writer with no memory of the attempt.
        let relaunched = try await log.writer(for: phone)
        #expect(await relaunched.nextRef == .ref("phone", 2))
        for i in 0..<20 { _ = try await relaunched.append(.person, "later \(i)", parents: [], at: tA + 1) }
        let retried = try await relaunched.append(.person, "hello", parents: [], at: tA, nonce: nonce)
        #expect(retried.ref == .ref("phone", 1))
        #expect(await inner.turnWrites == 21)
        #expect(await relaunched.nextRef == .ref("phone", 22))
    }

    @Test func turnRecordsAreOnlyEverWrittenOnce() async throws {
        let db = InMemoryRecordDatabase()
        let log = TurnLog(database: db)
        let w = try await log.writer(for: phone)
        for i in 0..<5 { _ = try await w.append(.person, "\(i)", parents: [], at: tA) }
        let writes = await db.writes
        #expect(writes.filter { $0.type == Turn.recordType }.count == 5)
        #expect(writes.filter { $0.type == "Append" }.count == 5)
        #expect(Set(writes.map(\.id)).count == writes.count)
    }

    @Test func aFailedAppendThatDidNotCommitIsWrittenOnRetry() async throws {
        let inner = InMemoryRecordDatabase()
        let log = TurnLog(database: DropOnceDatabase(inner: inner))
        let w = try await log.writer(for: phone)
        let nonce = UUID().uuidString
        await #expect(throws: RecordDatabaseError.self) {
            _ = try await w.append(.person, "hello", parents: [], at: tA, nonce: nonce)
        }
        let b = try await w.append(.person, "meanwhile", parents: [], at: tA + 1)
        #expect(b.ref.sequence == 1)
        let retried = try await w.append(.person, "hello", parents: [], at: tA, nonce: nonce)
        #expect(retried.ref.sequence == 2)
        #expect(try await log.read(device: phone, after: 0).map(\.text) == ["meanwhile", "hello"])
    }

    @Test func identicalContentFromAnotherWriterIsASecondTurn() async throws {
        for delta in [0.0, 0.0005, 0.002] {
            let db = InMemoryRecordDatabase()
            let log = TurnLog(database: db)
            let w1 = try await log.writer(for: phone)
            let w2 = try await log.writer(for: phone)
            let a = try await w1.append(.person, "ok", parents: [], at: tA)
            let b = try await w2.append(.person, "ok", parents: [], at: tA + delta)
            #expect(a.ref == .ref("phone", 1))
            #expect(b.ref == .ref("phone", 2))
            #expect(await db.turnWrites == 2)
        }
    }

    @Test func aRecordWithoutANonceReadsAsATurnAndMatchesNoRetry() async throws {
        let db = InMemoryRecordDatabase()
        var old = turnRecord(device: "phone", seq: 1, parents: [])
        old.fields.removeValue(forKey: "nonce")
        _ = try await db.save(old)
        let log = TurnLog(database: db)
        let read = try await log.read()
        #expect(read.isComplete)
        #expect(read[.ref("phone", 1)]?.nonce == "")

        // A writer that believes the log is empty collides with it and moves on.
        let blind = try await TurnLog(database: BlindQueryDatabase(inner: db)).writer(for: phone)
        #expect(await blind.nextRef.sequence == 2)
        let next = try await blind.append(.person, "t", parents: [], at: tA, nonce: "")
        #expect(next.ref.sequence == 2)
        #expect(!next.nonce.isEmpty)
        #expect(await db.turnWrites == 2)
    }

    @Test func aRetryWithoutTheNonceIsASecondTurn() async throws {
        let inner = InMemoryRecordDatabase()
        let log = TurnLog(database: FlakyOnceDatabase(inner: inner))
        let w = try await log.writer(for: phone)
        _ = try? await w.append(.person, "hello", parents: [], at: tA)
        let again = try await w.append(.person, "hello", parents: [], at: tA)
        #expect(again.ref.sequence == 2)
    }

    @Test func malformedRecordAtTheTailIsSkippedAndReported() async throws {
        let db = InMemoryRecordDatabase()
        _ = try await db.save(turnRecord(device: "phone", seq: 1, parents: []))
        var bad = turnRecord(device: "phone", seq: 2, parents: ["phone/1"])
        bad["role"] = .string("narrator")
        _ = try await db.save(bad)
        let log = TurnLog(database: db)
        let w = try await log.writer(for: phone)
        let t = try await w.append(.person, "next", parents: [], at: tA)
        #expect(t.ref.sequence == 3)
        #expect(try await log.read().missing == [.ref("phone", 2)])
    }

    @Test func forcedSameSequenceCollisionNeverOverwrites() async throws {
        for _ in 0..<20 {
            let db = InMemoryRecordDatabase()
            let log = TurnLog(database: db)
            let w1 = try await log.writer(for: phone)
            let w2 = try await log.writer(for: phone)
            let barrier = Barrier(parties: 2)
            await db.setBeforeSave { _ in await barrier.arrive() }
            async let a: Turn = w1.append(.person, "a", parents: [], at: tA)
            async let b: Turn = w2.append(.person, "b", parents: [], at: tA)
            let both = try await [a, b]
            await db.setBeforeSave(nil)
            let writes = await db.writes
            #expect(Set(writes.map(\.id)).count == writes.count)
            #expect(Set(both.map(\.ref)).count == 2)
            #expect(try await log.read(device: phone, after: 0).map(\.text).sorted() == ["a", "b"])
        }
    }

    @Test func manyWritersForOneDeviceNeverOverwrite() async throws {
        for _ in 0..<10 {
            let db = InMemoryRecordDatabase()
            let log = TurnLog(database: db)
            var writers: [TurnWriter] = []
            for _ in 0..<4 { writers.append(try await log.writer(for: phone)) }
            var wrote = 0
            await withTaskGroup(of: Bool.self) { g in
                for (i, w) in writers.enumerated() {
                    for j in 0..<3 {
                        g.addTask { (try? await w.append(.person, "w\(i)-\(j)", parents: [], at: tA)) != nil }
                    }
                }
                for await ok in g where ok { wrote += 1 }
            }
            let writes = await db.writes
            #expect(Set(writes.map(\.id)).count == writes.count)
            #expect(writes.filter { $0.type == Turn.recordType }.count == wrote)
            #expect(wrote == 12)
        }
    }
}

/// The log read in its two halves, for a reader that wants records beside it in one request.
@Suite struct TurnLogProbeTests {
    @Test func theFeedFetchesNothingByID() async throws {
        let db = CountingFetchDatabase(inner: InMemoryRecordDatabase())
        let log = TurnLog(database: db)
        _ = try await log.writer(for: phone).append(.person, "one", parents: [], at: tA)
        let before = db.fetches
        let seen = try await log.feed()
        #expect(seen.ordered.map(\.text) == ["one"])
        // Mutant: `feed()` as the whole `read()`, probe included.
        #expect(db.fetches == before)
    }

    @Test func recordsAskedBesideTheProbeComeInItsOneRequest() async throws {
        let inner = InMemoryRecordDatabase()
        let db = CountingFetchDatabase(inner: inner)
        let log = TurnLog(database: db)
        _ = try await log.writer(for: phone).append(.person, "one", parents: [], at: tA, nonce: "n1")
        let wanted = RecordID("choice/model")
        _ = try await inner.save(Record(type: "ModelChoice", id: wanted, fields: ["model": .string("opus")]))
        let marker = TurnLog.markerID(appendedUnder: "n1")
        let absent = RecordID("nothing/here")
        let seen = try await log.feed()
        let before = db.fetches
        let (read, fetched) = try await log.probed(seen, also: [wanted, marker, absent])
        // Mutant: what is asked beside the probe fetched in a request of its own.
        #expect(db.fetches == before + 1)
        #expect(read.free == [.ref("phone", 2)])
        #expect(fetched[wanted]?.string("model") == "opus")
        // Only what was asked beside the log comes back, never the probe's own records.
        #expect(Set(fetched.keys) == [wanted, marker])
        #expect(try await log.turn(marker: fetched[marker], nonce: "n1")?.text == "one")
        #expect(try await log.turn(marker: nil, nonce: "n1") == nil)
    }

    @Test func aProbeThatFindsAHiddenTurnStillAnswersWhatWasAskedBesideIt() async throws {
        let inner = InMemoryRecordDatabase()
        let log = TurnLog(database: StaleTailDatabase(inner: inner))
        let w = try await TurnLog(database: inner).writer(for: phone)
        let one = try await w.append(.person, "one", parents: [], at: tA)
        _ = try await w.append(.assistant, "two", parents: [one.ref], at: tA + 1, nonce: "n2")
        let marker = TurnLog.markerID(appendedUnder: "n2")
        let (read, fetched) = try await log.probed(try await log.feed(), also: [marker])
        #expect(!read.isComplete)
        #expect(read.missing == [.ref("phone", 2)])
        #expect(fetched[marker] != nil)
    }

    /// A phone's word that its turn is saved: the turn the feed is behind on, fetched by ID in the
    /// probe's one request, is read into the transcript, and the read is complete.
    @Test func aTurnToldSavedIsReadInByIDWithTheProbe() async throws {
        let inner = InMemoryRecordDatabase()
        let db = CountingFetchDatabase(inner: StaleTailDatabase(inner: inner))
        let log = TurnLog(database: db)
        let w = try await TurnLog(database: inner).writer(for: phone)
        let one = try await w.append(.person, "one", parents: [], at: tA)
        let two = try await w.append(.assistant, "two", parents: [one.ref], at: tA + 1)
        let three = try await w.append(.person, "three", parents: [two.ref], at: tA + 2, nonce: "n3")
        let seen = try await log.feed()
        #expect(seen[three.ref] == nil)
        let marker = TurnLog.markerID(appendedUnder: "n3")
        let before = db.fetches
        let (read, fetched) = try await log.probed(seen, also: [marker], through: three.ref)
        #expect(db.fetches == before + 1)
        // Mutant: the turn told saved reported missing as any hidden turn is.
        #expect(read.isComplete)
        #expect(read.heads == [three.ref])
        #expect(read[three.ref]?.text == "three")
        #expect(read.free == [.ref("phone", 4)])
        #expect(fetched[marker] != nil)
    }

    /// Word of a save never makes a read complete that is not: the device's turn after the one
    /// told, a turn told that is not there or not a turn, or another device's hidden turn.
    @Test func aTurnToldSavedLeavesTheReadIncompleteWhereItIs() async throws {
        let inner = InMemoryRecordDatabase()
        let log = TurnLog(database: StaleTailDatabase(inner: inner))
        let w = try await TurnLog(database: inner).writer(for: phone)
        let one = try await w.append(.person, "one", parents: [], at: tA)
        // The feed is behind on the phone's newest, which is not the turn told.
        let two = try await w.append(.person, "two", parents: [one.ref], at: tA + 1)
        let seen = try await log.feed()
        let (behind, _) = try await log.probed(seen, through: one.ref)
        #expect(!behind.isComplete)
        // The feed behind on the turn told and one after it: the one told is read in, and the
        // one after leaves the read incomplete.
        let three = try await w.append(.person, "three", parents: [two.ref], at: tA + 2)
        let behindBoth = TurnLog(database: Hiding(inner, [two.ref, three.ref]))
        let (after, _) = try await behindBoth.probed(try await behindBoth.feed(), through: two.ref)
        #expect(after[two.ref]?.text == "two")
        // Mutant: the turn after the one told not probed.
        #expect(!after.isComplete)
        #expect(after.missing.contains(three.ref))
        // A turn told that is not in the log.
        let (absent, _) = try await log.probed(try await log.feed(), through: .ref("phone", 9))
        #expect(!absent.isComplete)
        #expect(absent.missing.contains(.ref("phone", 9)))
        #expect(absent[.ref("phone", 9)] == nil)
        // A record under a turn's name that does not parse is no turn.
        _ = try await inner.save(Record(type: Turn.recordType, id: Turn.recordID(for: .ref("tablet", 1)), fields: [:]))
        let (broken, _) = try await log.probed(try await log.feed(), through: .ref("tablet", 1))
        #expect(!broken.isComplete)
        #expect(broken[.ref("tablet", 1)] == nil)
    }
}

/// A store whose feed and queries leave out the turns named, which a fetch by ID still finds.
/// Counts the saves asked of the database under it, the refused ones too.
private final class CountingSaves: ForwardingDatabase, @unchecked Sendable {
    let base: any RecordDatabase
    private let count = OSAllocatedUnfairLock(initialState: 0)
    init(_ base: any RecordDatabase) { self.base = base }
    var saves: Int { count.withLock { $0 } }
    func save(_ records: [Record], through base: any RecordDatabase) async throws -> [Record] {
        count.withLock { $0 += 1 }
        return try await base.save(records)
    }
}

private struct Hiding: ForwardingDatabase {
    let base: any RecordDatabase
    let hidden: Set<RecordID>
    init(_ base: any RecordDatabase, _ refs: [TurnRef]) {
        self.base = base
        hidden = Set(refs.map(Turn.recordID(for:)))
    }
    func records(ofType type: String, through base: any RecordDatabase) async throws -> [Record] {
        try await base.records(ofType: type).filter { !hidden.contains($0.id) }
    }
    func query(_ query: RecordQuery, through base: any RecordDatabase) async throws -> [Record] {
        try await base.query(query).filter { !hidden.contains($0.id) }
    }
}
