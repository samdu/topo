import Foundation
import Testing
import TopoCore
import TopoCoreTesting
import TopoTurn
@testable import TopoMind

/// A store whose zone answers no listing of any type while it is closed, as CloudKit's does until
/// the zone's feed has been walked (`ZoneMirror` answers every type from the one walk).
private final class UnwalkedZone: ForwardingDatabase, @unchecked Sendable {
    let base: any RecordDatabase
    private let lock = NSLock()
    private var closed = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    init(_ base: any RecordDatabase) { self.base = base }

    var holding: Int { lock.withLock { waiters.count } }
    func close() { lock.withLock { closed = true } }
    func open() {
        let resumed = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            closed = false
            defer { waiters = [] }
            return waiters
        }
        resumed.forEach { $0.resume() }
    }

    func records(ofType type: String, through base: any RecordDatabase) async throws -> [Record] {
        await withCheckedContinuation { continuation in
            let now = lock.withLock { () -> Bool in
                if closed { waiters.append(continuation) }
                return !closed
            }
            if now { continuation.resume() }
        }
        return try await base.records(ofType: type)
    }
}

extension HubRig {
    /// A hub whose zone feed can be held unanswered, as a Mac's is while it downloads a long history.
    func firstReading(over database: any RecordDatabase, probe: any LeaseProbe = Confirming()) -> HubMind {
        let configuration = self.configuration
        return HubMind(database: database, device: hubID, endpoint: "127.0.0.1:1", probe: probe,
                       brain: brain, login: { await MindLogin.check(configuration) },
                       model: { .sonnet }, timing: fast, poll: .milliseconds(100), holdCheck: .milliseconds(100),
                       readPatience: .milliseconds(100))
    }

    /// `count` exchanges of the phone and an earlier Mac, all answered.
    func history(_ count: Int) async throws {
        let log = TurnLog(database: db)
        let phone = try await log.writer(for: phoneID), mac = try await log.writer(for: DeviceID("mac-earlier"))
        var last: [TurnRef] = []
        for n in 1...count {
            last = [try await phone.append(.person, "question \(n).", parents: last).ref]
            last = [try await mac.append(.assistant, "answer \(n).", parents: last).ref]
        }
    }

}

/// A hub whose history is still downloading: the person's message is answered from the log's end,
/// and the history, once it is in, is not told to the mind as news.
@Suite(.serialized) struct HubFirstReadTests {
    @Test func aNewMindAnswersBeforeTheHistoryIsIn() async throws {
        let h = try HubRig()
        try await h.history(100)
        let gated = UnwalkedZone(h.db)
        gated.close()
        defer { gated.open() }
        let hub = h.firstReading(over: gated)
        await hub.turnOn()
        let person = try await h.phoneSays("hello there")
        #expect(try await eventually { try await h.replies().last?.parents == [person.ref] })
        // The feed has answered nothing, and was asked once.
        #expect(gated.holding == 1)
        #expect(h.rig.inputs.count == 1)
        let input = try #require(h.rig.inputs.first)
        #expect(input.contains("the last \(NativeBrain.contextLimit) turns"))
        #expect(input.contains("answer 100."))
        #expect(!input.contains("question 50."))

        // The history comes in behind: the next message is told none of it.
        gated.open()
        let again = try await h.phoneSays("and again")
        #expect(try await eventually { try await h.replies().last?.parents == [again.ref] })
        #expect(h.rig.inputs.count == 2)
        let second = try #require(h.rig.inputs.last)
        #expect(second.contains("and again"))
        #expect(!second.contains("question"))
        #expect(!second.contains("Meanwhile"))
        await hub.turnOff()
    }

    @Test func aMindWithAConversationIsToldWhatItMissedAndNoMore() async throws {
        let h = try HubRig()
        try await h.history(100)
        let gated = UnwalkedZone(h.db)
        let hub = h.firstReading(over: gated)
        await hub.turnOn()
        let first = try await h.phoneSays("hello there")
        #expect(try await eventually { try await h.replies().last?.parents == [first.ref] })
        await hub.turnOff()

        // While it was away, more is said than a new mind would be told; then its copy is gone.
        try await h.history(30, from: "missed")
        gated.close()
        defer { gated.open() }
        let back = h.firstReading(over: gated)
        await back.turnOn()
        let person = try await h.phoneSays("are you back")
        #expect(try await eventually { try await h.replies().last?.parents == [person.ref] })
        let input = try #require(h.rig.inputs.last)
        #expect(input.contains("missed question 1."))
        #expect(input.contains("missed answer 30."))
        #expect(!input.contains("answer 100."))
        await back.turnOff()
    }

    @Test func aPhonesLeaseIsLookedAtWithoutTheHistory() async throws {
        let h = try HubRig()
        try await h.history(60)
        let phone = try await h.phoneHoldingLease()
        let person = try await h.phoneSays("hello")
        let gated = UnwalkedZone(h.db)
        gated.close()
        defer { gated.open() }
        let hub = h.firstReading(over: gated, probe: EndpointOnly())
        await hub.turnOn()
        #expect(await eventually { await hub.snapshot().phase == .deferring })
        #expect(try await h.phoneReplies(to: person, under: phone) != nil)
        #expect(await eventually { await hub.snapshot().phase == .answering })
        #expect(!h.rig.inputs.contains { $0.contains("hello") })
        await hub.turnOff()
        await phone.abandon()
    }
}

extension HubRig {
    /// More exchanges after the log's heads as they are, their words begun with `word`.
    func history(_ count: Int, from word: String) async throws {
        let log = TurnLog(database: db)
        let phone = try await log.writer(for: phoneID), mac = try await log.writer(for: DeviceID("mac-earlier"))
        var last = try await log.read().heads
        for n in 1...count {
            last = [try await phone.append(.person, "\(word) question \(n).", parents: last).ref]
            last = [try await mac.append(.assistant, "\(word) answer \(n).", parents: last).ref]
        }
    }
}

@Suite struct MindCoverageTests {
    @Test func theFirstTurnMissingIsAfterTheRunFromOne() {
        let phone = DeviceID("phone")
        var seen = MindCoverage()
        #expect(seen.firstMissing(of: phone, upTo: 3) == 1)
        seen.insert(upTo: [phone: 5, DeviceID("mac"): 0])
        #expect(seen.count == 5)
        #expect(seen.firstMissing(of: phone, upTo: 5) == nil)
        seen.insert([TurnRef(device: phone, sequence: 7)])
        #expect(seen.firstMissing(of: phone, upTo: 9) == 6)
    }
}
