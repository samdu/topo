import Foundation
import Observation
import Testing
import os
import TopoCore
import TopoCoreTesting
@testable import TopoTurn

/// One model for the conversation: each device's copy of the choice, and the record they share.
@MainActor @Suite struct SharedModelTests {
    let phone = DeviceID("ios-phone"), pad = DeviceID("ios-pad")

    func defaults() -> UserDefaults {
        let name = "SharedModelTests.\(UUID().uuidString)"
        let made = UserDefaults(suiteName: name)!
        made.removePersistentDomain(forName: name)
        return made
    }

    /// A read of the record taken whole, as the harness takes one.
    @discardableResult
    func follow(_ model: SharedModel, _ db: any RecordDatabase) async throws -> Bool {
        let since = model.changes
        return model.take(try await db.fetch(ModelChoice.recordID), since: since)
    }

    @Test func aChoiceMadeOnOneDeviceIsTakenByAnother() async throws {
        let db = InMemoryRecordDatabase()
        let one = SharedModel(defaults: defaults(), database: db), other = SharedModel(defaults: defaults(), database: db)
        one.choose(.fable)
        await one.say(by: phone)
        #expect(!one.isUnsaid)
        #expect(try await follow(other, db))
        #expect(other.model == .fable)
        #expect(!other.isUnsaid)
        #expect(try await follow(other, db) == false)
    }

    /// What draws the model is told when it changes: by a choice made here, and by another device's.
    /// Mutant: `model` read from the defaults, which tells nobody.
    @Test func aViewOfTheModelIsToldOfAChoiceMadeHereAndOfOneTaken() async throws {
        let db = InMemoryRecordDatabase()
        let menu = SharedModel(defaults: defaults(), database: db), other = SharedModel(defaults: defaults(), database: db)
        let told = OSAllocatedUnfairLock(initialState: 0)
        func watch() { withObservationTracking { _ = menu.model } onChange: { told.withLock { $0 += 1 } } }
        watch()
        menu.choose(.opus)
        #expect(told.withLock { $0 } == 1)
        await menu.say(by: phone)
        other.choose(.fable)
        await other.say(by: pad)
        watch()
        await menu.follow(by: phone)
        #expect(told.withLock { $0 } == 2)
        #expect(menu.model == .fable)
    }

    /// The Mac's menu, which reads no log: one round takes another device's choice, and says one
    /// made here that waits.
    @Test func aRoundOfFollowingTakesTheZonesChoiceAndSaysOneMadeHere() async throws {
        let db = InMemoryRecordDatabase()
        try await ModelChoice.say(.opus, at: Date(timeIntervalSinceNow: -60), by: pad, to: db)
        let menu = SharedModel(defaults: defaults(), database: db)
        await menu.follow(by: phone)
        #expect(menu.model == .opus)
        menu.choose(.fable)
        await menu.follow(by: phone)
        #expect(menu.model == .fable)
        #expect(!menu.isUnsaid)
        #expect(try await ModelChoice.read(from: db) == .fable)
    }

    /// Mutant: a device whose copy is behind saying it, which undoes the newer choice.
    @Test func aDeviceThatIsBehindWritesNothingOverTheNewerChoice() async throws {
        let db = InMemoryRecordDatabase()
        let behind = SharedModel(defaults: defaults(), database: db), other = SharedModel(defaults: defaults(), database: db)
        behind.choose(.opus)
        await behind.say(by: phone)
        other.choose(.fable)
        await other.say(by: pad)
        #expect(behind.model == .opus)
        await behind.say(by: phone)
        #expect(try await ModelChoice.read(from: db) == .fable)
    }

    /// A choice made out of iCloud's reach stands here against the older one in the zone, through
    /// a launch, and is said when it can be.
    @Test func aChoiceThatCouldNotBeSaidStandsUntilItIs() async throws {
        let db = InMemoryRecordDatabase(), kept = defaults()
        try await ModelChoice.say(.sonnet, by: pad, to: db)
        let offline = SharedModel(defaults: kept, database: Unreachable(db))
        offline.choose(.opus)
        await offline.say(by: phone)
        #expect(offline.isUnsaid)
        #expect(!offline.needsSaying, "tried again at once")
        let relaunched = SharedModel(defaults: kept, database: db)
        #expect(try await follow(relaunched, db) == false)
        #expect(relaunched.model == .opus)
        await relaunched.say(by: phone)
        #expect(try await ModelChoice.read(from: db) == .opus)
        #expect(!relaunched.isUnsaid)
    }

    /// Mutant: a read begun before the choice was made, landing after it was said, taking it back.
    @Test func aReadBegunBeforeTheChoiceTakesNothing() async throws {
        let db = InMemoryRecordDatabase()
        try await ModelChoice.say(.sonnet, by: pad, to: db)
        let model = SharedModel(defaults: defaults(), database: db)
        let since = model.changes, old = try await db.fetch(ModelChoice.recordID)
        model.choose(.opus)
        let during = model.changes
        await model.say(by: phone)
        #expect(!model.take(old, since: since))
        #expect(!model.take(old, since: during))
        #expect(model.model == .opus)
    }

    /// A choice made while the last one's save is out is said by the same call. Mutant: the choice
    /// made meanwhile counted as said with the one before it.
    @Test func aSecondChoiceDuringTheFirstsSaveIsSaidToo() async throws {
        let db = HoldingDatabase(InMemoryRecordDatabase())
        let model = SharedModel(defaults: defaults(), database: db)
        db.holdNextSave()
        model.choose(.opus)
        let first = Task { await model.say(by: phone) }
        while !db.holding { await Task.yield() }
        model.choose(.fable)
        #expect(!model.needsSaying, "a second save beside the first")
        db.release()
        _ = await first.value
        #expect(try await ModelChoice.read(from: db) == .fable)
        #expect(!model.isUnsaid)
    }

    /// The last choice wins whenever each reaches the zone. Mutant: a choice made out of reach
    /// written over one made elsewhere since.
    @Test func theLaterChoiceWinsHoweverLateTheOtherLands() async throws {
        let db = InMemoryRecordDatabase(), kept = defaults(), noon = Date(timeIntervalSince1970: 1_800_000_000)
        let offline = SharedModel(defaults: kept, database: Unreachable(db), now: { noon })
        offline.choose(.opus)
        await offline.say(by: phone)
        let reader = SharedModel(defaults: defaults(), database: db, now: { noon })
        reader.choose(.opus)
        let other = SharedModel(defaults: defaults(), database: db, now: { noon + 60 })
        other.choose(.fable)
        await other.say(by: pad)
        // Said again before any read: the later choice is found there and taken.
        let back = SharedModel(defaults: kept, database: db)
        #expect(await back.say(by: phone))
        #expect(back.model == .fable)
        #expect(!back.isUnsaid)
        #expect(try await ModelChoice.read(from: db) == .fable)
        // And by a read alone.
        #expect(reader.isUnsaid)
        #expect(try await follow(reader, db))
        #expect(reader.model == .fable)
        #expect(!reader.isUnsaid)
    }

    /// A save that landed and whose answer was lost does not come back over a later choice.
    @Test func aChoiceThatLandedUnansweredIsNotWrittenAgainOverALaterOne() async throws {
        let inner = InMemoryRecordDatabase(), kept = defaults(), noon = Date(timeIntervalSince1970: 1_800_000_000)
        let lost = SharedModel(defaults: kept, database: Unanswered(inner), now: { noon })
        lost.choose(.opus)
        await lost.say(by: phone)
        #expect(try await ModelChoice.read(from: inner) == .opus)
        #expect(lost.isUnsaid)
        let other = SharedModel(defaults: defaults(), database: inner, now: { noon + 60 })
        try await follow(other, inner)
        other.choose(.fable)
        await other.say(by: pad)
        let relaunched = SharedModel(defaults: kept, database: inner)
        #expect(try await follow(relaunched, inner))
        await relaunched.say(by: phone)
        #expect(relaunched.model == .fable)
        #expect(try await ModelChoice.read(from: inner) == .fable)
    }

    /// A choice iCloud refuses is tried less and less often, and a new one at once.
    @Test func aRefusedChoiceIsTriedLessOften() async throws {
        let clock = Ticks()
        let model = SharedModel(defaults: defaults(), database: Unreachable(InMemoryRecordDatabase()), uptime: { clock.at })
        model.choose(.opus)
        var tries = 0
        // An hour of an open chat's reads, five seconds apart.
        for _ in 0..<720 {
            if model.needsSaying { tries += 1; await model.say(by: phone) }
            clock.at += 5
        }
        #expect((10...20).contains(tries), "\(tries)")
        model.choose(.fable)
        #expect(model.needsSaying)
    }

    /// Two reads that overlap: the older, landing last, does not undo what the newer brought.
    @Test func anOlderReadLandingLastTakesNothing() async throws {
        let db = InMemoryRecordDatabase()
        try await ModelChoice.say(.opus, by: pad, to: db)
        let model = SharedModel(defaults: defaults(), database: db)
        let since = model.changes, old = try await db.fetch(ModelChoice.recordID)
        try await ModelChoice.say(.fable, by: pad, to: db)
        #expect(try await follow(model, db))
        #expect(!model.take(old, since: since))
        #expect(model.model == .fable)
    }

    /// With no record yet, a setting kept here is the first choice; a device that never chose
    /// says nothing, and a record that names no choice is left alone.
    @Test func aKeptSettingIsTheFirstChoiceAndTheDefaultIsNone() async throws {
        let db = InMemoryRecordDatabase(), kept = defaults()
        let fresh = SharedModel(defaults: defaults(), database: db)
        try await follow(fresh, db)
        #expect(!fresh.isUnsaid)
        kept.set("claude-opus-5", forKey: SharedModel.key)
        let chose = SharedModel(defaults: kept, database: db)
        try await follow(chose, db)
        #expect(chose.needsSaying)
        await chose.say(by: phone)
        #expect(try await ModelChoice.read(from: db) == .opus)

        // A setting found with no record is older than any choice made: one made meanwhile stands.
        let raced = InMemoryRecordDatabase(), old = defaults()
        old.set("opus", forKey: SharedModel.key)
        let behind = SharedModel(defaults: old, database: raced)
        try await follow(behind, raced)
        #expect(behind.needsSaying)
        try await ModelChoice.say(.fable, by: pad, to: raced)
        await behind.say(by: phone)
        #expect(behind.model == .fable)
        #expect(try await ModelChoice.read(from: raced) == .fable)

        let odd = InMemoryRecordDatabase()
        _ = try await odd.save([Record(type: ModelChoice.recordType, id: ModelChoice.recordID, fields: ["model": .string("newer")], changeTag: nil)])
        try await follow(chose, odd)
        #expect(chose.model == .opus)
        #expect(!chose.isUnsaid)
    }
}

private struct Unreachable: ForwardingDatabase {
    struct Gone: Error {}
    let base: any RecordDatabase
    init(_ base: any RecordDatabase) { self.base = base }
    func save(_ records: [Record], through base: any RecordDatabase) async throws -> [Record] {
        throw RecordDatabaseError.unavailable(underlying: Gone())
    }
}

/// Applies a save and loses its answer, as a request that ran out on a slow link may.
private struct Unanswered: ForwardingDatabase {
    let base: any RecordDatabase
    init(_ base: any RecordDatabase) { self.base = base }
    func save(_ records: [Record], through base: any RecordDatabase) async throws -> [Record] {
        _ = try await base.save(records)
        throw RecordDatabaseError.unavailable(underlying: Unreachable.Gone())
    }
}

@MainActor private final class Ticks { var at: TimeInterval = 0 }
