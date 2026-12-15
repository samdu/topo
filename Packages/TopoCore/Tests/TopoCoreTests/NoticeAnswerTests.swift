import Foundation
import Testing
@testable import TopoCore
import TopoCoreTesting

@Suite struct NoticeAnswerTests {
    let hub = DeviceID("mac-1")
    let phone = DeviceID("ios-1")
    let notice = "hub-1a2b3c4d"

    /// Review Focus 1 of the plan: the first create for a notice wins, and a tap, a withdrawal or an
    /// expiry that comes after it is `taken`, handed the winner; the record is the first one's.
    /// Mutant: a create that saves over what is there (a tagged save of a fetched record), so the
    /// last writer wins.
    @Test(arguments: ContractStore.allCases) func firstWriterWins(_ kind: ContractStore) async throws {
        let db = try ContractDB(kind)
        let first = NoticeAnswer.tap("ok", on: notice, sentBy: hub, from: phone, at: tA)
        guard case .won(let won) = try await NoticeAnswers.create(first, in: db.base) else {
            Issue.record("the first create did not win"); return
        }
        #expect(won.nonce == first.nonce)
        #expect(won.done == false)
        let rivals = [
            NoticeAnswer.tap("no", on: notice, sentBy: hub, from: DeviceID("watch-1"), at: tA + 1),
            NoticeAnswer.withdrawal(of: notice, sentBy: hub, from: hub, at: tA + 2),
            NoticeAnswer.expiry(of: notice, to: "no", sentBy: hub, from: hub, at: tA + 3),
        ]
        for rival in rivals {
            let created = try await NoticeAnswers.create(rival, in: db.base)
            guard case .taken(let standing) = created else { Issue.record("\(rival.outcome) was not taken: \(created)"); continue }
            #expect(standing.nonce == first.nonce)
            #expect(standing.button == "ok")
            #expect(standing.outcome == .answered)
        }
        let stored = try #require(await db.current(NoticeAnswer.recordID(notice: notice)))
        #expect(NoticeAnswer(record: stored)?.nonce == first.nonce)
        #expect(try await NoticeAnswers.answer(to: notice, in: db.base)?.button == "ok")
    }

    /// Eight creates for one notice sent at once: exactly one is `won`.
    @Test(arguments: ContractStore.allCases) func racingCreatesHaveOneWinner(_ kind: ContractStore) async throws {
        let db = try ContractDB(kind)
        let answers = (0..<8).map { i in
            i.isMultiple(of: 2)
                ? NoticeAnswer.tap("b\(i)", on: notice, sentBy: hub, from: phone, at: tA + Double(i))
                : NoticeAnswer.expiry(of: notice, to: "b\(i)", sentBy: hub, from: hub, at: tA + Double(i))
        }
        let results = try await withThrowingTaskGroup(of: NoticeAnswers.Created.self) { group in
            for answer in answers { group.addTask { try await NoticeAnswers.create(answer, in: db.base) } }
            return try await group.reduce(into: []) { $0.append($1) }
        }
        let winners = results.compactMap { (created: NoticeAnswers.Created) -> NoticeAnswer? in
            if case .won(let a) = created { return a }
            return nil
        }
        #expect(winners.count == 1)
        let standing = try #require(try await NoticeAnswers.answer(to: notice, in: db.base))
        #expect(winners.first?.nonce == standing.nonce)
        for case .taken(let a) in results { #expect(a.nonce == standing.nonce) }
    }

    /// A create that ran out at its bound but landed, sent again under the same nonce, is this
    /// answer's own and `won`; the same tap under a fresh nonce would be `taken`.
    /// Mutant: the retry judged by its own save alone, so it reads as `taken` and the tap is lost.
    @Test func aCreateThatRanOutButLandedIsWonOnItsRetry() async throws {
        let store = HoldingDatabase(InMemoryRecordDatabase())
        let bounded = store.answering(within: 0.05)
        let tap = NoticeAnswer.tap("ok", on: notice, sentBy: hub, from: phone, at: tA)
        store.holdNextSave(landing: true)
        let ranOut = await #expect(throws: RecordDatabaseError.self) { try await NoticeAnswers.create(tap, in: bounded) }
        #expect(ranOut?.case == .unavailable)
        store.release()
        let standing = try #require(try await NoticeAnswers.answer(to: notice, in: store))
        #expect(try await NoticeAnswers.create(tap, in: store) == .won(standing))
        var other = tap
        other.nonce = "another"
        guard case .taken = try await NoticeAnswers.create(other, in: store) else { Issue.record("a fresh nonce won"); return }
    }

    /// The done mark is one compare-and-set: of two doers over the same read, one is `marked` and
    /// the other `alreadyDone`, whichever order they land in; a third, later, is `alreadyDone` too,
    /// and the winner's own retry is `marked` again.
    /// Mutant: a mark that saves without the read's tag, or that takes any done record as its own.
    @Test(arguments: ContractStore.allCases) func theDoneMarkHasOneDoer(_ kind: ContractStore) async throws {
        let db = try ContractDB(kind)
        let tap = NoticeAnswer.tap("ok", on: notice, sentBy: hub, from: phone, at: tA)
        guard case .won(let read) = try await NoticeAnswers.create(tap, in: db.base) else { Issue.record("not won"); return }
        let results = try await withThrowingTaskGroup(of: NoticeAnswers.Marked.self) { group in
            for doer in ["one", "two"] { group.addTask { try await NoticeAnswers.markDone(read, by: doer, in: db.base) } }
            return try await group.reduce(into: []) { $0.append($1) }
        }
        let marked = results.filter { (m: NoticeAnswers.Marked) -> Bool in
            if case .marked = m { return true }
            return false
        }
        #expect(marked.count == 1)
        #expect(results.count - marked.count == 1)
        guard case .alreadyDone(let done) = try await NoticeAnswers.markDone(read, by: "three", in: db.base) else {
            Issue.record("a third mark over a stale read was not refused"); return
        }
        #expect(done.done)
        #expect(done.outcome == .answered)
        let winner = try #require(done.marker)
        guard case .marked = try await NoticeAnswers.markDone(read, by: winner, in: db.base) else {
            Issue.record("the winner's retry was not its own"); return
        }
    }

    /// A mark that ran out at its bound but landed is the doer's own on its retry under the same
    /// marker, over the stale read or a fresh one, and `alreadyDone` to any other doer.
    /// Mutant: a done record taken as another's whatever its marker, so the action is never done.
    @Test func aMarkThatRanOutButLandedIsMarkedOnItsRetry() async throws {
        let store = HoldingDatabase(InMemoryRecordDatabase())
        guard case .won(let read) = try await NoticeAnswers.create(
            .tap("ok", on: notice, sentBy: hub, from: phone, at: tA), in: store) else { Issue.record("not won"); return }
        store.holdNextSave(landing: true)
        let ranOut = await #expect(throws: RecordDatabaseError.self) {
            try await NoticeAnswers.markDone(read, by: "doer", in: store.answering(within: 0.05))
        }
        #expect(ranOut?.case == .unavailable)
        store.release()
        guard case .marked(let mine) = try await NoticeAnswers.markDone(read, by: "doer", in: store) else {
            Issue.record("the retry over the stale read was not marked"); return
        }
        #expect(mine.marker == "doer")
        let fresh = try #require(try await NoticeAnswers.answer(to: notice, in: store))
        guard case .marked = try await NoticeAnswers.markDone(fresh, by: "doer", in: store) else {
            Issue.record("the retry over a fresh read was not marked"); return
        }
        guard case .alreadyDone = try await NoticeAnswers.markDone(fresh, by: "sweep", in: store) else {
            Issue.record("another doer was marked"); return
        }
    }

    /// A late mark is done as `late`, keeping the button tapped; it has one doer like any mark.
    @Test func aLateMarkKeepsTheButtonAndIsDone() async throws {
        let db = InMemoryRecordDatabase()
        guard case .won(let read) = try await NoticeAnswers.create(
            .tap("ok", on: notice, sentBy: hub, from: phone, at: tA), in: db) else { Issue.record("not won"); return }
        guard case .marked(let late) = try await NoticeAnswers.markDone(read, by: "doer", late: true, in: db) else {
            Issue.record("not marked"); return
        }
        #expect(late.outcome == .late)
        #expect(late.button == "ok")
        #expect(late.done)
        guard case .alreadyDone = try await NoticeAnswers.markDone(read, by: "other", in: db) else { Issue.record("marked twice"); return }
    }

    /// A withdrawal and an expiry are created done: no doer takes either up.
    @Test func aWithdrawalAndAnExpiryAreCreatedDone() async throws {
        let db = InMemoryRecordDatabase()
        for (n, answer) in [NoticeAnswer.withdrawal(of: "\(notice)-w", sentBy: hub, from: hub, at: tA),
                            NoticeAnswer.expiry(of: "\(notice)-e", to: "no", sentBy: hub, from: hub, at: tA)].enumerated() {
            guard case .won(let made) = try await NoticeAnswers.create(answer, in: db) else { Issue.record("\(n) not won"); continue }
            #expect(made.done)
            #expect(made.marker == nil)
            guard case .alreadyDone = try await NoticeAnswers.markDone(made, by: "doer", in: db) else { Issue.record("\(n) marked"); continue }
        }
        // A withdrawal sent again under its own nonce, after one that landed, is its own.
        let withdrawal = NoticeAnswer.withdrawal(of: "\(notice)-w", sentBy: hub, from: hub, at: tA + 5)
        var again = withdrawal
        again.nonce = try #require(try await NoticeAnswers.answer(to: "\(notice)-w", in: db)?.nonce)
        guard case .won = try await NoticeAnswers.create(again, in: db) else { Issue.record("a landed withdrawal was taken"); return }
        guard case .taken = try await NoticeAnswers.create(withdrawal, in: db) else { Issue.record("a fresh nonce won"); return }
    }

    /// A create the reader would refuse, or one as `late`, writes nothing: a notice nobody could
    /// answer afterwards is worse than a tap refused.
    @Test func aMalformedCreateWritesNothing() async throws {
        let db = InMemoryRecordDatabase()
        let bad = [
            NoticeAnswer.tap("OK", on: notice, sentBy: hub, from: phone, at: tA),
            NoticeAnswer.tap("ok", on: "hub/1", sentBy: hub, from: phone, at: tA),
            NoticeAnswer(notice: notice, outcome: .late, button: "ok", sender: hub, device: phone, at: tA),
            NoticeAnswer(notice: notice, outcome: .answered, button: nil, sender: hub, device: phone, at: tA),
            NoticeAnswer(notice: notice, outcome: .answered, button: "ok", sender: hub, device: DeviceID(""), at: tA),
            { var a = NoticeAnswer.tap("ok", on: notice, sentBy: hub, from: phone, at: tA); a.status = "0"; return a }(),
            { var a = NoticeAnswer.tap("ok", on: notice, sentBy: hub, from: phone, at: tA); a.marker = "m"; return a }(),
            { var a = NoticeAnswer.tap("ok", on: notice, sentBy: hub, from: phone, at: tA); a.done = true; return a }(),
            { var a = NoticeAnswer.withdrawal(of: notice, sentBy: hub, from: hub, at: tA); a.done = false; return a }(),
        ]
        for answer in bad {
            await #expect(throws: NoticeAnswers.Failure.malformed) { try await NoticeAnswers.create(answer, in: db) }
        }
        #expect(try await db.records(ofType: NoticeAnswer.recordType).isEmpty)
    }

    /// Every field the writer writes is read back as itself, sender and device apart.
    @Test func theRecordReadsBackAsWritten() throws {
        var answer = NoticeAnswer.tap("ok", on: notice, sentBy: hub, from: phone, at: tA, nonce: "n-1")
        answer.done = true
        answer.marker = "m-1"
        answer.status = "0"
        let read = try #require(NoticeAnswer(record: answer.record))
        #expect(read == answer)
        #expect(read.sender == hub)
        #expect(read.device == phone)
    }

    /// The status is written once the answer is done, over the mark's read, and only an exit or a
    /// named status: an answer not done, or words, are refused with nothing written.
    @Test func theStatusIsAnExitOrANamedOneOnADoneAnswer() async throws {
        let db = InMemoryRecordDatabase()
        guard case .won(let read) = try await NoticeAnswers.create(
            .tap("ok", on: notice, sentBy: hub, from: phone, at: tA), in: db) else { Issue.record("not won"); return }
        await #expect(throws: NoticeAnswers.Failure.badStatus) { try await NoticeAnswers.record(status: "0", on: read, in: db) }
        guard case .marked(let done) = try await NoticeAnswers.markDone(read, by: "doer", in: db) else { Issue.record("not marked"); return }
        await #expect(throws: NoticeAnswers.Failure.badStatus) {
            try await NoticeAnswers.record(status: "the lights are off", on: done, in: db)
        }
        #expect(try await NoticeAnswers.answer(to: notice, in: db)?.status == nil)
        let said = try await NoticeAnswers.record(status: "needs-permission", on: done, in: db)
        #expect(said.status == "needs-permission")
        #expect(try await NoticeAnswers.answer(to: notice, in: db)?.status == "needs-permission")
        // Over a stale read: the store refuses it.
        await #expect(throws: RecordDatabaseError.self) { try await NoticeAnswers.record(status: "1", on: done, in: db) }
    }

    /// A record under a notice's name that does not read as an answer is neither won nor taken, and
    /// nothing is written over it.
    @Test func aRecordThatDoesNotReadAsAnAnswerIsUnreadable() async throws {
        let db = InMemoryRecordDatabase()
        let id = NoticeAnswer.recordID(notice: notice)
        _ = try await db.save(Record(type: NoticeAnswer.recordType, id: id, fields: ["notice": .string(notice)]))
        await #expect(throws: NoticeAnswers.Failure.unreadable(id)) {
            try await NoticeAnswers.create(.tap("ok", on: notice, sentBy: hub, from: phone, at: tA), in: db)
        }
        await #expect(throws: NoticeAnswers.Failure.unreadable(id)) { try await NoticeAnswers.answer(to: notice, in: db) }
        #expect(await db.current(id)?.fields.count == 1)
    }

    /// What the reader refuses: each field out of shape takes the record down as an answer.
    @Test func theReaderRefusesWhatIsOutOfShape() throws {
        let good = NoticeAnswer.tap("ok", on: notice, sentBy: hub, from: phone, at: tA).record
        #expect(NoticeAnswer(record: good) != nil)
        func without(_ field: String) -> Record { var r = good; r.fields[field] = nil; return r }
        func with(_ field: String, _ value: FieldValue) -> Record { var r = good; r.fields[field] = value; return r }
        let refused: [(String, Record)] = [
            ("another type", { var r = good; r.type = "Alert"; return r }()),
            ("another name", { var r = good; r.id = RecordID("notice-answer/hub-other"); return r }()),
            ("an id with a slash", { var r = with("notice", .string("hub/1")); r.id = NoticeAnswer.recordID(notice: "hub/1"); return r }()),
            ("no outcome", without("outcome")),
            ("an unknown outcome", with("outcome", .string("maybe"))),
            ("no sender", without("sender")),
            ("no device", without("device")),
            ("no time", without("at")),
            ("no nonce", without("nonce")),
            ("done neither 0 nor 1", with("done", .int(2))),
            ("an answer without a button", without("button")),
            ("a button past its limit", with("button", .string(String(repeating: "a", count: 17)))),
            ("a button in capitals", with("button", .string("OK"))),
            ("a withdrawal with a button", with("outcome", .string("withdrawn"))),
            ("a status on an answer not done", with("status", .string("0"))),
            ("a marker on an answer not done", with("marker", .string("m"))),
            ("words for a status", { var r = with("status", .string("lights off")); r.fields["done"] = .int(1); return r }()),
            ("a button that is not a string", with("button", .int(1))),
            ("a status that is not a string", { var r = with("status", .int(0)); r.fields["done"] = .int(1); return r }()),
            ("a marker that is not a string", { var r = with("marker", .int(1)); r.fields["done"] = .int(1); return r }()),
            ("a withdrawal with a button that is not a string", { var r = with("outcome", .string("withdrawn")); r.fields["button"] = .int(1); r.fields["done"] = .int(1); return r }()),
        ]
        for (what, record) in refused { #expect(NoticeAnswer(record: record) == nil, "\(what) was read") }
        var withdrawn = NoticeAnswer.withdrawal(of: notice, sentBy: hub, from: hub, at: tA).record
        #expect(NoticeAnswer(record: withdrawn)?.button == nil)
        withdrawn.fields["status"] = .string("-2")
        #expect(NoticeAnswer(record: withdrawn)?.status == "-2")
        // A named status a later build writes still reads.
        withdrawn.fields["status"] = .string("timed-out")
        #expect(NoticeAnswer(record: withdrawn)?.status == "timed-out")
    }

    /// The record carries ids, times and a status alone: no field a notice's words could be in.
    @Test func theRecordCarriesNoWords() {
        var answer = NoticeAnswer.tap("ok", on: notice, sentBy: hub, from: phone, at: tA)
        answer.done = true
        answer.marker = "m"
        answer.status = "0"
        #expect(Set(answer.record.fields.keys)
            == ["notice", "outcome", "button", "sender", "device", "at", "nonce", "done", "marker", "status", "sequence"])
        #expect(answer.record.int("sequence") == 1)
    }

    /// The last day's answers come newest first, from the feed, leaving out older ones and records
    /// that do not read.
    @Test func answersSinceAreNewestFirst() async throws {
        let db = InMemoryRecordDatabase()
        for (n, at) in [(1, tA - 90_000), (2, tA - 60), (3, tA - 10), (4, tA - 30)] {
            _ = try await NoticeAnswers.create(.tap("ok", on: "topo-\(n)", sentBy: phone, from: phone, at: at), in: db)
        }
        _ = try await db.save(Record(type: NoticeAnswer.recordType, id: NoticeAnswer.recordID(notice: "topo-junk"),
                                     fields: ["notice": .string("topo-junk")]))
        let answers = try await NoticeAnswers.answers(since: tA - 86_400, in: db)
        #expect(answers.map(\.notice) == ["topo-3", "topo-4", "topo-2"])
    }
}
