import Foundation
import Testing
@testable import TopoCore
import TopoCoreTesting

/// The record a phone leaves for a hub to watch an activity's source (docs/plans/activity-push.md, #1136).
@Suite struct ActivityWatchTests {
    let phone = DeviceID("ios-1")
    let id = "6F9619FF-8B86-D011-B42D-00CF4FC964FF"
    let at = Date(timeIntervalSince1970: 1_793_580_000.25)

    private func watch(until: Date? = nil, shown: String? = nil) -> ActivityWatch {
        ActivityWatch(activity: id, caller: phone, url: "https://h/progress/x", until: until, shown: shown, started: at, askedAt: at)
    }

    @Test func itIsReadBackAsWritten() async throws {
        let database = InMemoryRecordDatabase()
        for written in [watch(), watch(until: at.addingTimeInterval(1234.5), shown: "{}")] {
            try await written.save(in: database)
            let record = try #require(await database.current(ActivityWatch.recordID(for: id)))
            #expect(ActivityWatch(record: record) == written)
            #expect(written.expiresAt == at.addingTimeInterval(12 * 3600))
        }
    }

    /// Mutants: a field Production's `ToolCall` lacks; a `sequence` the subscription pushes for.
    @Test func onlyDeployedFieldsAndNoPush() {
        let deployed: Set = ["call", "target", "caller", "argv", "state", "askedAt", "expiresAt", "sequence", "status", "text", "evidence"]
        let record = watch(until: at, shown: "{}").record()
        #expect(record.type == "ToolCall")
        #expect(Set(record.fields.keys).subtracting(deployed).isEmpty)
        #expect(record.int("sequence") == 0)
    }

    /// Mutant: one of the type's three records read as another, so a request is run as a call or a post.
    @Test func itIsNeitherACallNorAPost() {
        let record = watch().record()
        #expect(ActivityPost(record: record) == nil)
        #expect(RemoteCall(record: record) == nil)
        #expect(ActivityWatch(record: ActivityPost(activity: id, caller: phone, ask: .update(json: "{}")).record) == nil)
        for argv in [["activity", "watch", "other", "https://h"], ["activity", "watch", id], ["activity", "update", id, "{}"],
                     ["activity", "watch", id, "https://h", "soon"], ["activity", "watch", id, "https://h", "1", "2"], []] {
            var bad = record
            bad.fields["argv"] = .strings(argv)
            #expect(ActivityWatch(record: bad) == nil, "\(argv)")
        }
    }

    /// Mutant: the sweep leaving requests, or taking a call.
    @Test func theSweepTakesOnlyWhatHasExpired() async throws {
        let database = InMemoryRecordDatabase()
        try await watch().save(in: database)
        _ = try await database.save(RemoteCall(target: phone, caller: phone, argv: ["timer"], askedAt: at, expiresAt: at).record)
        await ActivityPosts.sweep(in: database, now: at.addingTimeInterval(11 * 3600))
        #expect(await database.current(ActivityWatch.recordID(for: id)) != nil)
        await ActivityPosts.sweep(in: database, now: at.addingTimeInterval(13 * 3600))
        #expect(await database.current(ActivityWatch.recordID(for: id)) == nil)
        #expect(await database.current(RemoteCall.recordID(for: phone)) != nil)
    }

    /// The hub's one write to a request. Mutants: it made over what the phone has written since; the
    /// rest of the request lost; one the phone has deleted put back, which nothing would delete again.
    @Test func aMovedUntilStandsOnlyOverTheRecordRead() async throws {
        let database = InMemoryRecordDatabase(), later = at.addingTimeInterval(99)
        try await watch(until: at, shown: "{}").save(in: database)
        let read = try #require(await database.current(ActivityWatch.recordID(for: id)))
        #expect(try await ActivityWatch.move(read, until: later, in: database))
        let moved = try #require(await database.current(ActivityWatch.recordID(for: id)))
        #expect(ActivityWatch(record: moved) == watch(until: later, shown: "{}"))
        #expect(moved.int("sequence") == 0)
        #expect(try await ActivityWatch.move(read, until: at, in: database) == false)
        #expect(await database.current(ActivityWatch.recordID(for: id)).flatMap(ActivityWatch.init(record:))?.until == later)
        try await database.delete([ActivityWatch.recordID(for: id)])
        #expect(try await ActivityWatch.move(moved, until: at, in: database) == false)
        #expect(await database.current(ActivityWatch.recordID(for: id)) == nil)
    }
}
