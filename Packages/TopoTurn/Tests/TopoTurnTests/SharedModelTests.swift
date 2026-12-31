import Foundation
import Testing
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
        #expect(offline.needsSaying)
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

    @Test func aSecondChoiceDuringTheFirstsSaveIsSaidToo() async throws {
        let db = InMemoryRecordDatabase()
        let model = SharedModel(defaults: defaults(), database: db)
        model.choose(.opus)
        async let first: Void = model.say(by: phone)
        await Task.yield()
        model.choose(.fable)
        await model.say(by: phone)
        await first
        #expect(try await ModelChoice.read(from: db) == .fable)
        #expect(!model.isUnsaid)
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
