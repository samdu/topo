import Foundation
import Testing
@testable import TopoCore
import TopoCoreTesting

@Suite struct RemoteCallTests {
    let hub = DeviceID("mac-1")
    let phone = DeviceID("ios-1")

    @Test func aCallIsClaimedRunAndAnsweredOnce() async throws {
        let database = InMemoryRecordDatabase()
        let ran = Counter()
        let asking = Task {
            try await RemoteCalls.call(["timer", "start", "5m"], on: phone, from: hub, in: database, interval: 0.02, wake: { _ in
                // Two wakes for one call: one runs it.
                async let first = RemoteCalls.serve(phone, in: database, evidence: { _ in "via=test" }) { call in
                    await ran.add(); return (0, call.argv.joined(separator: " "))
                }
                async let second = RemoteCalls.serve(phone, in: database) { _ in await ran.add(); return (0, "twice") }
                _ = await (first, second)
            })
        }
        let answer = try await asking.value
        #expect(answer.state == .done)
        #expect(answer.status == 0)
        #expect(await ran.value == 1)
        #expect(answer.text == "timer start 5m" || answer.text == "twice")
    }

    @Test func aCallNobodyClaimsIsCancelledAndNeverRuns() async throws {
        let database = InMemoryRecordDatabase()
        await #expect(throws: RemoteCalls.Failure.unclaimed) {
            try await RemoteCalls.call(["notify", "late"], on: phone, from: hub, in: database, claimWithin: 0.05, interval: 0.02)
        }
        let ran = await RemoteCalls.serve(phone, in: database) { _ in (0, "ran") }
        #expect(ran == nil)
    }

    @Test func aCallPastItsTimeIsNotClaimed() async throws {
        let database = InMemoryRecordDatabase()
        let call = RemoteCall(target: phone, caller: hub, argv: ["timer"], askedAt: Date(timeIntervalSinceNow: -600),
                              expiresAt: Date(timeIntervalSinceNow: -555))
        _ = try await database.save(call.record)
        #expect(await RemoteCalls.serve(phone, in: database) { _ in (0, "ran") } == nil)
    }

    /// The call is in time when the slot is read and past it once the claim has answered.
    /// Mutant: the time judged before the claim alone, so a claim that landed late runs its tool.
    @Test func aClaimThatAnswersPastTheCallsTimeRunsNothingAndCancelsTheCall() async throws {
        let database = InMemoryRecordDatabase()
        let began = Date()
        let call = RemoteCall(target: phone, caller: hub, argv: ["timer"], askedAt: began, expiresAt: began.addingTimeInterval(45))
        _ = try await database.save(call.record)
        let ran = Counter()
        let looks = Looks()
        // The first look at the clock is the read's; every later one is after the claim's save.
        let served = await RemoteCalls.serve(phone, in: database, now: {
            looks.next() == 1 ? began.addingTimeInterval(44) : began.addingTimeInterval(46)
        }) { _ in await ran.add(); return (0, "ran") }
        #expect(served == nil)
        #expect(await ran.value == 0)
        let left = try #require(await database.current(RemoteCall.recordID(for: phone)).flatMap(RemoteCall.init(record:)))
        #expect(left.state == .cancelled)
    }

    /// Mutant: the louder wake sent at its time whatever the slot has shown, so a call the phone
    /// is already running (a permission's prompt up) puts an alert on every device.
    @Test func aCallAlreadyClaimedIsNotWokenFor() async throws {
        let database = InMemoryRecordDatabase()
        let wakes = Counter()
        let asking = Task {
            try await RemoteCalls.call(["notify", "hi"], on: phone, from: hub, in: database, interval: 0.02, wakeAfter: 0.3,
                                       wake: { _ in await wakes.add() })
        }
        // The record's own push reached the phone: it claims at once and takes a while to answer.
        var served: RemoteCall?
        for _ in 0..<100 where served == nil {
            served = await RemoteCalls.serve(phone, in: database) { _ in
                try? await Task.sleep(for: .milliseconds(700))
                return (0, "done")
            }
            if served == nil { try await Task.sleep(for: .milliseconds(10)) }
        }
        #expect(try await asking.value.state == .done)
        #expect(await wakes.value == 0)
    }

    /// Mutant: a cancellation the store refuses tried for as long as the slot can be read.
    @Test func aCallWhoseCancellationCannotBeSavedStopsWaitingAtTheBound() async throws {
        let database = RefusesSecondSave()
        let began = Date()
        let looks = Looks()
        // The clock runs a minute a look: past the claim's time, then past the run's bound.
        await #expect(throws: RemoteCalls.Failure.unanswered) {
            try await RemoteCalls.call(["notify", "late"], on: phone, from: hub, in: database, claimWithin: 45, interval: 0.01,
                                       now: { began.addingTimeInterval(Double(looks.next()) * 60) })
        }
    }

    @Test func anotherDevicesSlotIsNotServed() async throws {
        let database = InMemoryRecordDatabase()
        let call = RemoteCall(target: phone, caller: hub, argv: ["timer"], expiresAt: Date(timeIntervalSinceNow: 30))
        _ = try await database.save(call.record)
        #expect(await RemoteCalls.serve(DeviceID("ios-2"), in: database) { _ in (0, "ran") } == nil)
    }

    @Test func aStandingCallHoldsTheSlot() async throws {
        let database = InMemoryRecordDatabase()
        let call = RemoteCall(target: phone, caller: hub, argv: ["timer"], expiresAt: Date(timeIntervalSinceNow: 30))
        _ = try await database.save(call.record)
        await #expect(throws: RemoteCalls.Failure.busy) {
            try await RemoteCalls.call(["notify"], on: phone, from: hub, in: database, interval: 0.02)
        }
    }

    @Test func anAnswerPastTheLimitIsCut() {
        var call = RemoteCall(target: phone, caller: hub, argv: ["log"], expiresAt: Date())
        call.text = String(repeating: "a", count: RemoteCall.textLimit + 10)
        #expect(call.record.string("text")?.count == RemoteCall.textLimit)
    }
}

/// A store that takes the first save, the call's, and refuses every one after it.
private actor RefusesSecondSave: ForwardingDatabase {
    let inner = InMemoryRecordDatabase()
    nonisolated var base: any RecordDatabase { inner }
    private var saves = 0
    func save(_ records: [Record], through base: any RecordDatabase) async throws -> [Record] {
        saves += 1
        guard saves == 1 else { throw RecordDatabaseError.unavailable(underlying: URLError(.notConnectedToInternet)) }
        return try await base.save(records)
    }
}

/// Counts looks at a clock, from any thread.
private final class Looks: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int { lock.withLock { count += 1; return count } }
}

private actor Counter {
    var value = 0
    func add() { value += 1 }
}

@Suite struct ReplyFrameActivityTests {
    @Test func activityFramesRoundTrip() {
        for frame in [ReplyFrame.thinking(), .using(name: "Write", path: "/a b/c.md"), .using(name: "Bash", path: nil), .used(),
                      .using(name: "Bash", path: nil, id: "toolu_01AB", summary: "List the files"),
                      .used(id: "toolu_01AB", ok: false, size: 412), .thinking(id: "thought-2")] {
            let line = String(decoding: frame.line, as: UTF8.self).trimmingCharacters(in: .newlines)
            #expect(ReplyFrame(line: line) == frame)
        }
    }

    /// A hub built before the steps sends the old shapes, and a phone built before them reads the
    /// new ones as the old: the keys it does not know are passed over.
    @Test func theOldShapesStillParseAndTheNewOnesReadAsThemWithoutTheirKeys() {
        #expect(ReplyFrame(line: #"{"k":"using","n":"Read","p":"/a.md"}"#) == .using(name: "Read", path: "/a.md"))
        #expect(ReplyFrame(line: #"{"k":"used"}"#) == .used())
        // A thought from a hub built before its id is one begun, with none; one whose id is not
        // one is none either.
        #expect(ReplyFrame(line: #"{"k":"thinking"}"#) == .thinking())
        #expect(ReplyFrame(line: #"{"k":"thinking","i":"../x"}"#) == .thinking())
        #expect(String(decoding: ReplyFrame.thinking().line, as: UTF8.self) == "{\"k\":\"thinking\"}\n")
        // An id that is not one, a size that is a boolean and an ok that is a number are none.
        #expect(ReplyFrame(line: #"{"k":"used","i":"../x","ok":1,"z":true}"#) == .used())
        let long = String(repeating: "s", count: ToolStep.summaryMax + 20)
        guard case .using(_, _, _, let summary)? = ReplyFrame(line: #"{"k":"using","n":"Bash","s":"\#(long)"}"#) else {
            Issue.record("no using"); return
        }
        #expect(summary?.count == ToolStep.summaryMax)
    }

    @Test func aStepsAnswerRoundTripsInLinesWithinTheirLimit() {
        let step = StepContent(input: "command: ls\n" + String(repeating: "é\"", count: 3_000),
                               output: String(repeating: "line\n", count: 4_000), ok: false)
        let lines = StepLine.lines(for: step, within: 1_024)
        #expect(lines.count > 2)
        #expect(lines.allSatisfy { $0.count <= 1_024 })
        var reading = StepContent.Reading()
        var got: StepContent?
        for data in lines {
            let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
            guard let line = StepLine(line: text) else { Issue.record("a line that is not one"); return }
            if case .done(let step) = reading.take(line) { got = step }
        }
        #expect(got == step)
        #expect(reading.take(.input("more")) == .refused)
        var backwards = StepContent.Reading()
        _ = backwards.take(.output("x"))
        #expect(backwards.take(.input("y")) == .refused)
        #expect(StepLine.isID("toolu_01ABC-x"))
        #expect(!StepLine.isID("a b") && !StepLine.isID("") && !StepLine.isID(String(repeating: "a", count: 65)))
    }

    @Test func aCallWithNoResultEndsWithNoOutcomeAndALineOfAnotherKindIsPassedOver() {
        let running = StepContent(input: "command: sleep 9")
        #expect(running.ok == nil)
        let lines = StepLine.lines(for: running, within: 1_024).map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .newlines) }
        #expect(lines.last == #"{"k":"end"}"#)
        #expect(StepLine(line: #"{"k":"end"}"#) == .end(ok: nil))
        #expect(StepLine(line: #"{"k":"end","ok":1}"#) == .end(ok: nil), "an ok that is no boolean is no outcome")
        #expect(StepLine(line: #"{"k":"end","ok":false}"#) == .end(ok: false))
        #expect(StepLine(line: #"{"k":"meta","x":1}"#) == .other("meta"))
        var reading = StepContent.Reading()
        #expect(reading.take(.input("i")) == .more)
        #expect(reading.take(.other("meta")) == .more)
        #expect(reading.take(.output("o")) == .more)
        #expect(reading.take(.other("later")) == .more)
        #expect(reading.take(.end(ok: true)) == .done(StepContent(input: "i", output: "o", ok: true)))
    }
}

@Suite struct InboxTests {
    @Test func aBatchIsReadFromATurnTheInboxSentAndFromNoOther() {
        #expect(Inbox.batch(in: Inbox.heading + "\n\nCalendar: dentist at 3.\nMail: two new.") == "Calendar: dentist at 3.\nMail: two new.")
        #expect(Inbox.batch(in: "What is in my inbox?") == nil)
        #expect(Inbox.size(of: "a\nb\n\nc") == "3 lines")
        #expect(Inbox.size(of: "one two three") == "3 words")
    }
}
