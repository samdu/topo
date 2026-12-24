import Foundation
import TopoCore
import TopoCoreTesting
import TopoTools
import XCTest

@testable import Topo

/// The hub's `topo activity`, in the phone's suite since the hub's app has none.
final class HubActivityToolTests: XCTestCase {
    private let database = InMemoryRecordDatabase()
    private let hub = DeviceID("mac-test")
    private let id = "6F9619FF-8B86-D011-B42D-00CF4FC964FF"

    private func tool(wait: TimeInterval = 0.05) -> HubActivityTool {
        HubActivityTool(hub: hub, database: database, phone: { .ok("phone: " + $0.joined(separator: " ") + "\n") }, wait: wait, interval: 0.01)
    }

    private func waiting() async throws -> ActivityPost? { try await ActivityPosts.waiting(for: [id], in: database).first }

    /// Mutant: an unanswered post said as done.
    func testAPostNobodyTookIsSaidAsSaved() async throws {
        let reply = await tool().run(["update", id, #"{"relevance": 1}"#])
        XCTAssertEqual(reply.status, ToolReply.ok)
        XCTAssertEqual(reply.text, HubActivityTool.unanswered)
        for word in ["has not said it took it", "gone", "id", "too old"] { XCTAssertTrue(reply.text.contains(word), word) }
        let post = try await waiting()
        XCTAssertEqual(post?.ask, .update(json: #"{"relevance":1}"#))
    }

    func testThePhonesAnswerIsTheHubs() async throws {
        let tool = tool(wait: 5), arguments = ["end", id, "--dismiss", "now"]
        let asking = Task { await tool.run(arguments) }
        var post: ActivityPost?
        for _ in 0..<500 where post == nil {
            post = try await waiting()
            if post == nil { try await Task.sleep(for: .milliseconds(5)) }
        }
        let found = try XCTUnwrap(post)
        XCTAssertEqual(found.ask, .end(dismiss: "now", json: nil))
        _ = try await ActivityPosts.mark(found, status: 1, text: "topo: no activity\n", evidence: "via=push", in: database)
        let reply = await asking.value
        XCTAssertEqual(reply, .failed("topo: no activity\n"))
    }

    /// Mutant: the document posted as given, so a refused field put over a waiting good one loses both.
    func testARefusedFieldIsNotPosted() async throws {
        _ = await tool().run(["update", id, #"{"tint": "primary"}"#])
        let reply = await tool().run(["update", id, #"{"tint": "mauve", "relevance": 3, "poll": "https://example.com/p"}"#])
        XCTAssertEqual(reply.status, ToolReply.refused)
        XCTAssertTrue(reply.text.contains("note: tint "), reply.text)
        XCTAssertTrue(reply.text.contains("poll is set at the start"), reply.text)
        let post = try await waiting()
        XCTAssertEqual(post?.ask, .update(json: #"{"relevance":3,"tint":"primary"}"#))
    }

    func testWhatCannotBePostedPostsNothing() async throws {
        let past = ToolDates.write(Date(timeIntervalSinceNow: -60))
        for arguments in [["update", id, "nope"], ["update", id, "{}"], ["update", id, #"{"tint": "mauve"}"#], ["update", "a/b", #"{"relevance": 1}"#],
                          ["end", id, "--dismiss", past], ["end", id, "--dismiss"], ["end", id, "{}", "{}"], ["update", id], ["nudge"]] {
            let reply = await tool().run(arguments)
            XCTAssertTrue([ToolReply.usage, ToolReply.refused].contains(reply.status), "\(arguments): \(reply.text)")
        }
        let all = try await database.records(ofType: RemoteCall.recordType)
        XCTAssertTrue(all.isEmpty)
    }

    /// Mutant: a save that failed said as nothing changed, or as saved.
    func testASaveNotConfirmedIsSaidAsThat() async throws {
        let tool = HubActivityTool(hub: hub, database: RefusesSaves(inner: database), phone: { _ in .ok("") }, wait: 0.05, interval: 0.01)
        let reply = await tool.run(["update", id, #"{"relevance": 1}"#])
        XCTAssertEqual(reply.status, ToolReply.failed)
        XCTAssertTrue(reply.text.contains("may or may not be saved"), reply.text)
        _ = await self.tool().run(["end", id, "--dismiss", "now", #"{"relevance": 2}"#])
        let post = try await waiting()
        XCTAssertEqual(post?.ask, .end(dismiss: "now", json: #"{"relevance":2}"#))
        let after = await self.tool().run(["update", id, #"{"relevance": 3}"#])
        XCTAssertEqual(after.status, ToolReply.failed)
        XCTAssertTrue(after.text.contains("nothing follows it"), after.text)
    }

    /// A start and the listing are the phone's to do.
    func testAStartAndTheListingAreCalls() async throws {
        let start = await tool().run(["start", "job", "{}"])
        XCTAssertEqual(start.text, "phone: activity start job {}\n")
        let list = await tool().run([])
        XCTAssertEqual(list.text, "phone: activity\n")
        let all = try await database.records(ofType: RemoteCall.recordType)
        XCTAssertTrue(all.isEmpty)
    }
}
