import Foundation
import Testing
@testable import TopoCore
import TopoCoreTesting

/// Review Focus of docs/plans/activity-push.md, the record's half: what a hub posts for a phone's
/// activity, over what, and what the phone's mark leaves.
@Suite struct ActivityPostTests {
    let hub = DeviceID("mac-1")
    let id = "6F9619FF-8B86-D011-B42D-00CF4FC964FF"

    private func json(_ ask: ActivityPost.Ask) throws -> [String: String] {
        let text: String? = switch ask { case .update(let json): json; case .end(_, let json): json }
        let written = try #require(text)
        let object = try JSONSerialization.jsonObject(with: Data(written.utf8))
        return try #require(object as? [String: String])
    }

    /// Mutant: a post written over a waiting one whole, so the first update's fields are lost.
    @Test func aPostOverAWaitingOneKeepsBoth() async throws {
        let database = InMemoryRecordDatabase()
        _ = try await ActivityPosts.post(.update(json: #"{"tint":"primary","until":"a"}"#), for: id, from: hub, in: database)
        _ = try await ActivityPosts.post(.update(json: #"{"until":"b"}"#), for: id, from: hub, in: database)
        let waiting = try await ActivityPosts.waiting(for: [id], in: database)
        #expect(waiting.count == 1)
        #expect(try json(waiting[0].ask) == ["tint": "primary", "until": "b"])
        // An end carries what waited too, as the last thing drawn.
        _ = try await ActivityPosts.post(.end(dismiss: "now", json: nil), for: id, from: hub, in: database)
        let end = try #require(try await ActivityPosts.waiting(for: [id], in: database).first)
        guard case .end(let dismiss, _) = end.ask else { Issue.record("the end was not posted as one"); return }
        #expect(dismiss == "now")
        #expect(try json(end.ask) == ["tint": "primary", "until": "b"])
    }

    /// Mutant: the merge made over an applied post, so a field the phone has since changed comes back.
    @Test func aPostAfterAnAppliedOneStartsAfresh() async throws {
        let database = InMemoryRecordDatabase()
        let first = try await ActivityPosts.post(.update(json: #"{"tint":"primary"}"#), for: id, from: hub, in: database)
        #expect(try await ActivityPosts.mark(first, status: 0, text: "updated\n", evidence: "via=test", in: database))
        let second = try await ActivityPosts.post(.update(json: #"{"until":"b"}"#), for: id, from: hub, in: database)
        #expect(try json(second.ask) == ["until": "b"])
    }

    /// Mutant: an update written over a waiting end, so the activity never ends.
    @Test func nothingFollowsAnEnd() async throws {
        let database = InMemoryRecordDatabase()
        _ = try await ActivityPosts.post(.end(dismiss: nil, json: nil), for: id, from: hub, in: database)
        await #expect(throws: ActivityPosts.Failure.ending) {
            try await ActivityPosts.post(.update(json: "{}"), for: id, from: hub, in: database)
        }
        #expect(try await ActivityPosts.waiting(for: [id], in: database).first?.ask == .end(dismiss: nil, json: nil))
    }

    /// Mutant: the mark leaving `sequence` at 1, which the subscription pushes for.
    @Test func theMarkIsOutsideThePredicate() async throws {
        let database = InMemoryRecordDatabase()
        let post = try await ActivityPosts.post(.update(json: "{}"), for: id, from: hub, in: database)
        #expect(await database.current(ActivityPost.recordID(for: id))?.int("sequence") == 1)
        _ = try await ActivityPosts.mark(post, status: 0, text: "", evidence: "", in: database)
        #expect(await database.current(ActivityPost.recordID(for: id))?.int("sequence") == 0)
        #expect(try await ActivityPosts.waiting(for: [id], in: database).isEmpty)
        // The next post asks for a push again.
        _ = try await ActivityPosts.post(.update(json: "{}"), for: id, from: hub, in: database)
        #expect(await database.current(ActivityPost.recordID(for: id))?.int("sequence") == 1)
    }

    /// A field Production's `ToolCall` lacks is refused there and made silently in development.
    /// The set is `docs/cloudkit.md`'s row.
    @Test func onlyDeployedFields() async throws {
        let deployed: Set = ["call", "target", "caller", "argv", "state", "askedAt", "expiresAt", "sequence", "status", "text", "evidence"]
        let database = InMemoryRecordDatabase()
        let post = try await ActivityPosts.post(.end(dismiss: "now", json: "{}"), for: id, from: hub, in: database)
        _ = try await ActivityPosts.mark(post, status: 0, text: "t", evidence: "e", in: database)
        let record = try #require(await database.current(ActivityPost.recordID(for: id)))
        #expect(record.type == "ToolCall")
        #expect(Set(record.fields.keys).subtracting(deployed).isEmpty)
        #expect(Set(post.record.fields.keys).subtracting(deployed).isEmpty)
    }

    /// Mutant: the argv taken as written, so a record of any writer's runs another tool, or acts on
    /// an activity it is not named for.
    @Test func onlyAnUpdateOrAnEndOfItsOwnIsRead() async throws {
        let good = ActivityPost(activity: id, caller: hub, ask: .update(json: "{}")).record
        #expect(ActivityPost(record: good) != nil)
        for argv in [["notify", "update", id, "{}"], ["activity", "start", id, "{}"], ["activity", "update", "other", "{}"],
                     ["activity", "update", id], ["activity", "update", id, "{}", "more"], ["activity", "end", id, "a", "b"], []] {
            var record = good
            record.fields["argv"] = .strings(argv)
            #expect(ActivityPost(record: record) == nil, "\(argv)")
        }
    }

    /// The PM's third condition: a call is not made to wait, and no alert is written.
    @Test func aPostLeavesTheMailboxAndTheAlertAlone() async throws {
        let database = InMemoryRecordDatabase()
        let phone = DeviceID("ios-1")
        _ = try await ActivityPosts.post(.update(json: "{}"), for: id, from: hub, in: database)
        #expect(try await database.records(ofType: RemoteAlert.recordType).isEmpty)
        // Unclaimed, not busy: the slot was free to take the call.
        await #expect(throws: RemoteCalls.Failure.unclaimed) {
            try await RemoteCalls.call(["timer"], on: phone, from: hub, in: database, claimWithin: 0.05, interval: 0.02)
        }
        // And a phone built before posts, which serves its mailbox alone, runs nothing for one.
        #expect(await RemoteCalls.serve(phone, in: database) { _ in (0, "ran") } == nil)
        #expect(try await ActivityPosts.waiting(for: [id], in: database).count == 1)
    }

    /// Mutant: a mark saved over whatever is there, so a post that landed meanwhile is never applied.
    @Test func aMarkOverANewerPostIsRefused() async throws {
        let database = InMemoryRecordDatabase()
        let first = try await ActivityPosts.post(.update(json: #"{"tint":"a"}"#), for: id, from: hub, in: database)
        let second = try await ActivityPosts.post(.update(json: #"{"tint":"b"}"#), for: id, from: hub, in: database)
        #expect(try await ActivityPosts.mark(first, status: 0, text: "", evidence: "", in: database) == false)
        #expect(try await ActivityPosts.waiting(for: [id], in: database).map(\.id) == [second.id])
    }

    /// Two hubs at once. Mutant: a save refused by a newer record given up on, or made again whole.
    @Test func twoPostsAtOnceAreBothKept() async throws {
        let database = InMemoryRecordDatabase(), id = id, hub = hub
        async let one = ActivityPosts.post(.update(json: #"{"tint":"a"}"#), for: id, from: hub, in: database)
        async let two = ActivityPosts.post(.update(json: #"{"until":"b"}"#), for: id, from: DeviceID("mac-2"), in: database)
        _ = try await (one, two)
        let waiting = try #require(try await ActivityPosts.waiting(for: [id], in: database).first)
        #expect(try json(waiting.ask) == ["tint": "a", "until": "b"])
    }

    @Test func theAnswerIsThisPostsAlone() async throws {
        let database = InMemoryRecordDatabase()
        let first = try await ActivityPosts.post(.update(json: "{}"), for: id, from: hub, in: database)
        #expect(await ActivityPosts.answer(to: first, within: 0.05, interval: 0.01, in: database) == nil)
        _ = try await ActivityPosts.mark(first, status: 6, text: "note", evidence: "via=push", in: database)
        #expect(await ActivityPosts.answer(to: first, within: 1, interval: 0.01, in: database)?.status == 6)
        let second = try await ActivityPosts.post(.update(json: "{}"), for: id, from: hub, in: database)
        _ = try await ActivityPosts.mark(second, status: 0, text: "", evidence: "", in: database)
        #expect(await ActivityPosts.answer(to: first, within: 1, interval: 0.01, in: database) == nil)
    }

    /// Mutant: the read made with no bound, so the wait lasts as long as iCloud's silence.
    @Test(.timeLimit(.minutes(1))) func aStalledReadEndsWithTheWait() async throws {
        let store = InMemoryRecordDatabase(), held = HoldingDatabase(store)
        let post = try await ActivityPosts.post(.update(json: "{}"), for: id, from: hub, in: store)
        held.holdNextFetch()
        let asking = Task { await ActivityPosts.answer(to: post, within: 0.2, interval: 0.01, in: held) }
        let late = Task {
            try await Task.sleep(for: .seconds(10))
            held.release()
        }
        let answer = await asking.value
        #expect(answer == nil)
        #expect(held.holding, "the wait outlasted the stalled read")
        late.cancel()
        held.release()
    }

    /// Mutant: the sweep taking every `ToolCall`, a device's mailbox included.
    @Test func theSweepTakesOnlyOldPosts() async throws {
        let database = InMemoryRecordDatabase()
        let long = Date(timeIntervalSinceNow: -13 * 3600)
        _ = try await ActivityPosts.post(.update(json: "{}"), for: "old", from: hub, in: database, now: long)
        _ = try await ActivityPosts.post(.update(json: "{}"), for: "new", from: hub, in: database)
        let phone = DeviceID("ios-1")
        _ = try await database.save(RemoteCall(target: phone, caller: hub, argv: ["timer"], askedAt: long, expiresAt: long).record)
        await ActivityPosts.sweep(in: database)
        #expect(await database.current(ActivityPost.recordID(for: "old")) == nil)
        #expect(await database.current(ActivityPost.recordID(for: "new")) != nil)
        #expect(await database.current(RemoteCall.recordID(for: phone)) != nil)
    }
}
