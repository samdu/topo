import Foundation
import TopoCore
import TopoCoreTesting
import TopoTools
import XCTest

@testable import Topo

/// A tool that waits to be let go, then checks for cancellation before its effect, as every
/// phone tool does before its write.
private final class HeldTool: Tool, @unchecked Sendable {
    let name: String
    let summary = "a tool the test holds"
    let usage = "anything"
    private let lock = NSLock()
    private var _entered = false
    private var _released: Bool
    private var _effects = 0
    var entered: Bool { lock.withLock { _entered } }
    var effects: Int { lock.withLock { _effects } }

    init(_ name: String, held: Bool = false) {
        self.name = name
        _released = !held
    }

    func release() { lock.withLock { _released = true } }

    func run(_ arguments: [String]) async -> ToolReply {
        lock.withLock { _entered = true }
        while !lock.withLock({ _released }) { try? await Task.sleep(for: .milliseconds(10)) }
        if Task.isCancelled { return PhoneTool.late }
        lock.withLock { _effects += 1 }
        return .ok("done\n")
    }
}

/// The in-memory store, running a hook as a save of the call's slot is sent.
private actor SlotSaves: ForwardingDatabase {
    let inner = InMemoryRecordDatabase()
    nonisolated var base: any RecordDatabase { inner }
    private var hook: (@Sendable () async -> Void)?
    func onSave(_ run: (@Sendable () async -> Void)?) { hook = run }

    func save(_ records: [Record], through base: any RecordDatabase) async throws -> [Record] {
        let saved = try await base.save(records)
        if records.contains(where: { $0.type == RemoteCall.recordType }), let run = hook {
            hook = nil
            await run()
        }
        return saved
    }
}

/// The phone's end of a call a hub's mind asks of it: what a login's end does to one claimed or
/// running, and which tools a Mac may ask for at all.
@MainActor
final class RemoteCallRunnerTests: XCTestCase {
    private let phone = DeviceID("ios-test")
    private let hub = DeviceID("mac-test")

    /// The hub's side of a call, as `topo --device` makes it: returns once the call is in the
    /// slot, with the task that waits for its answer.
    private func ask(_ argv: [String], in database: any RecordDatabase) async throws -> Task<RemoteCall, any Error> {
        let slot = RemoteCall.recordID(for: phone)
        let before = try await database.fetch(slot)?.changeTag
        let phone = self.phone, hub = self.hub
        let asking = Task { try await RemoteCalls.call(argv, on: phone, from: hub, in: database, interval: 0.05) }
        for _ in 0..<500 {
            if let tag = try await database.fetch(slot)?.changeTag, tag != before { return asking }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("the call never reached the slot")
        return asking
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<500 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    /// Mutant: a login's end that stops the watch and leaves the tool a push or the app's coming
    /// to the front started, which takes its effect once the person answers its prompt.
    func testACallRunningWhenTheLoginEndsIsCancelledAndTakesNoEffect() async throws {
        let login = LoginLife()
        let database = InMemoryRecordDatabase()
        let tool = HeldTool("notify", held: true)
        let runner = RemoteCallRunner(login: login, device: phone)
        runner.install(tools: [tool], database: database)
        runner.follow(signedIn: true)
        let asking = try await ask(["notify", "hello"], in: database)
        let check = Task { await runner.check(via: "push") }
        let entered = await eventually { tool.entered }
        XCTAssertTrue(entered)
        login.end()
        tool.release()
        await check.value
        XCTAssertEqual(tool.effects, 0, "the tool took its effect after the login ended")
        let answered = try await asking.value
        XCTAssertEqual(answered.state, .done)
        XCTAssertEqual(answered.status, Int64(ToolReply.refused))
        XCTAssertEqual(answered.text, "topo: signed out on that device while the call ran\n")
    }

    /// Mutant: the login judged before the slot is read and not after the claim, so a call
    /// claimed as the login ends runs its tool.
    func testACallClaimedAsTheLoginEndsRunsNothing() async throws {
        let login = LoginLife()
        let database = SlotSaves()
        let tool = HeldTool("notify")
        let runner = RemoteCallRunner(login: login, device: phone)
        runner.install(tools: [tool], database: database)
        runner.follow(signedIn: true)
        let asking = try await ask(["notify", "hello"], in: database)
        // The next save of the slot is the runner's claim.
        await database.onSave { await MainActor.run { login.end() } }
        await runner.check(via: "push")
        XCTAssertFalse(tool.entered, "the tool ran for a call claimed as the login ended")
        let answered = try await asking.value
        XCTAssertEqual(answered.status, Int64(ToolReply.refused))
        XCTAssertEqual(answered.text, "topo: signed out on that device\n")
    }

    /// Mutant: a tool a Mac may not have (`control`, whose request sends a secret the phone
    /// keeps; `github` and `secret`, whose answers are tokens) added to `allowed`.
    func testAToolAMacMayNotAskForIsNotRun() async throws {
        let excluded = ["github", "secret", "files", "screen", "open-url", "photos", "music", "context", "control"]
        XCTAssertTrue(RemoteCallRunner.allowed.isDisjoint(with: excluded))
        let login = LoginLife()
        let database = InMemoryRecordDatabase()
        let tools = (excluded + ["notify"]).map { HeldTool($0) }
        let runner = RemoteCallRunner(login: login, device: phone)
        runner.install(tools: tools, database: database)
        runner.follow(signedIn: true)
        for tool in tools {
            let asking = try await ask([tool.name, "anything"], in: database)
            await runner.check(via: "push")
            let answered = try await asking.value
            XCTAssertEqual(answered.state, .done)
            if tool.name == "notify" {
                XCTAssertEqual(tool.effects, 1)
                XCTAssertEqual(answered.status, 0)
            } else {
                XCTAssertFalse(tool.entered, "\(tool.name) ran for a Mac")
                XCTAssertNotEqual(answered.status, 0, "\(tool.name) was answered as run")
            }
        }
    }

    /// A post for an activity shares a call's type and its push (`ActivityPost`). Mutant: the runner
    /// reading the type rather than its own mailbox, so a push for a post runs it as a call.
    func testAPostIsNotRunAsACall() async throws {
        let login = LoginLife()
        let database = InMemoryRecordDatabase()
        let tool = HeldTool("activity")
        let runner = RemoteCallRunner(login: login, device: phone)
        runner.install(tools: [tool], database: database)
        runner.follow(signedIn: true)
        _ = try await ActivityPosts.post(.update(json: "{}"), for: "A1", from: hub, in: database)
        await runner.check(via: "push")
        XCTAssertFalse(tool.entered)
        let waiting = try await ActivityPosts.waiting(for: ["A1"], in: database)
        XCTAssertEqual(waiting.count, 1)
    }

    /// Review Focus 10 of docs/plans/preview-in-app.md. Mutant: `RemoteCallRunner` running the
    /// call without `RemotePreview`, so a Mac's `widget preview` draws into the phone's guest.
    func testPreviewWritesNoHomeFile() async throws {
        let login = LoginLife()
        let database = InMemoryRecordDatabase()
        let widget = PreviewProbe()
        let runner = RemoteCallRunner(login: login, device: phone)
        runner.install(tools: [widget], database: database)
        runner.follow(signedIn: true)
        let asking = try await ask(["widget", "preview", "demo", "{}"], in: database)
        await runner.check(via: "push")
        let answered = try await asking.value
        XCTAssertEqual(answered.state, .done)
        XCTAssertEqual(answered.status, 0, answered.text ?? "")
        XCTAssertEqual(widget.seen, [answered.id], "the preview was not handed the call's records")
        // The probe saved its picture through the destination: the call's record, the phone's.
        let saved = try await PreviewImages.fetch(call: answered.id, n: 1, from: phone, in: database)
        XCTAssertEqual(saved, PreviewProbe.picture)
    }

    /// Review Focus 10. The guest's own `topo` reaches the tools through the tool service, which
    /// never sets `RemotePreview`, whatever the arguments: no call of the guest's writes a record.
    /// Mutant: the tool service setting `RemotePreview` for a call of the guest's.
    func testGuestCannotAskForRecords() async throws {
        let widget = PreviewProbe()
        let service = try ToolService(tools: [widget])
        let port = try await service.start()
        let token = await service.token
        for arguments in [["widget", "preview", "demo", "{}"],
                          ["widget", "preview", "demo", "{}", "--call", "0badf00d"],
                          ["widget", "preview", "demo", "{}", "--records", PreviewImages.prefix + "0badf00d-1"]] {
            var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(ToolService.path)")!)
            request.httpMethod = "POST"
            request.httpBody = ToolRequest.body(token: token, arguments)
            _ = try await URLSession.shared.data(for: request)
        }
        await service.stop()
        XCTAssertEqual(widget.calls, 3, "the guest's calls did not reach the tool")
        XCTAssertEqual(widget.seen, [], "a guest's call was handed a records destination")
    }
}

/// A `widget` that says whether its call was handed a records destination, and saves one picture
/// through it as the phone's preview does.
private final class PreviewProbe: Tool, @unchecked Sendable {
    static let picture = Data([0x89, 0x50, 0x4e, 0x47])
    let name = "widget"
    let summary = "a probe"
    let usage = "anything"
    private let lock = NSLock()
    private var _seen: [String] = []
    private var _calls = 0
    var seen: [String] { lock.withLock { _seen } }
    var calls: Int { lock.withLock { _calls } }

    func run(_ arguments: [String]) async -> ToolReply {
        lock.withLock { _calls += 1 }
        guard let remote = RemotePreview.current else { return .ok("home\n") }
        lock.withLock { _seen.append(remote.call) }
        do {
            try await remote.save(1, Self.picture)
        } catch {
            return .failed("unsaved\n")
        }
        return .ok(PreviewImages.recordID(call: remote.call, n: 1).name + "\n")
    }
}
