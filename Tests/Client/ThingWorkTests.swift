import SwiftUI
import TopoCore
import XCTest
@testable import Topo

/// Which Things an agent is at work on, what it did last, and the half-size Topo who shows it.
@MainActor
final class ThingWorkTests: XCTestCase {
    private var home: URL!
    private var work: ThingWork!

    override func setUp() async throws {
        home = FileManager.default.temporaryDirectory.appending(path: "topo-thing-work-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        work = ThingWork()
        work.agents = ThingAgents(home: home, secrets: { ["held-by-the-app"] })
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: home) }

    private var folder: URL { home.appending(path: ".claude/projects/-home-topo/S1/subagents") }

    private func write(_ id: String, for description: String, _ calls: [(name: String, input: String)] = []) throws {
        let lines = calls.enumerated().map { at, call in
            #"{"type":"assistant","message":{"id":"m\#(at)","role":"assistant","content":[{"type":"tool_use","id":"c\#(at)","name":"\#(call.name)","input":\#(call.input)}]}}"#
        }
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: folder.appending(path: "agent-\(id).jsonl"))
        try Data(#"{"agentType":"general-purpose","description":"\#(description)"}"#.utf8).write(to: folder.appending(path: "agent-\(id).meta.json"))
    }

    private func eventually(_ what: String, _ holds: () -> Bool) async throws {
        for _ in 0..<80 where !holds() { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(holds(), what)
    }

    /// By the id Claude Code says is running and no other, and finished once it is not.
    func testAThingIsBusyWhileItsAgentRuns() async throws {
        try write("a1", for: "things/packing: a list")
        try write("a2", for: "things/tracker: an old one")
        try write("a3", for: "look up the weather")
        XCTAssertNil(work.state(of: "packing"))
        work.running(["a1", "a3"])
        try await eventually("busy") { work.state(of: "packing") == .busy }
        XCTAssertNil(work.state(of: "tracker"), "an agent that is not running")
        XCTAssertEqual(work.pose(of: "packing"), .thinking)
        work.running(["a3"])
        XCTAssertEqual(work.state(of: "packing"), .finished)
        XCTAssertEqual(work.pose(of: "packing"), .idle)
        work.worked = ["tracker"]
        XCTAssertEqual(work.state(of: "tracker"), .finished)
        work.forget()
        XCTAssertNil(work.state(of: "packing"))
        XCTAssertNil(work.state(of: "tracker"))
    }

    /// Claude Code can say it runs before its files are there.
    func testAnAgentWhoseFilesComeLaterIsFound() async throws {
        work.running(["a1"])
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(work.state(of: "packing"))
        try write("a1", for: "things/packing: a list")
        try await eventually("found") { work.state(of: "packing") == .busy }
    }

    /// The last three calls, with the keys the app holds hidden, and the pose of the last.
    func testItsLastStepsAreReadAsItWorks() async throws {
        let calls: [(name: String, input: String)] = [("Bash", #"{"command":"ls"}"#), ("WebSearch", #"{"query":"hats"}"#), ("Bash", #"{"command":"curl -H held-by-the-app"}"#),
                     ("Write", #"{"file_path":"/home/topo/index.html","content":"x"}"#)]
        try write("a1", for: "things/packing: a list", Array(calls.prefix(1)))
        work.running(["a1"])
        try await eventually("busy") { work.state(of: "packing") == .busy }
        let following = Task { await work.follow() }
        try await eventually("the first") { work.latest["packing"]?.steps.count == 1 }
        XCTAssertEqual(work.pose(of: "packing"), .building)
        try write("a1", for: "things/packing: a list", calls)
        // Read once more as it ends, whatever is being followed.
        following.cancel()
        work.running([])
        try await eventually("the last three") { work.latest["packing"]?.steps.count == 3 }
        let steps = try XCTUnwrap(work.latest["packing"]?.steps).map { step -> String in
            guard case .call(let name, let summary, let input) = step.kind else { return "a thought" }
            XCTAssertEqual(input, "")
            return "\(name): \(summary)"
        }
        XCTAssertEqual(steps.map { $0.prefix(while: { $0 != ":" }) }, ["WebSearch", "Bash", "Write"])
        XCTAssertFalse(steps.joined().contains("held-by-the-app"), "\(steps)")
    }

    /// Every pixel of his picture at half the points, in the room he takes at rest, and each pose a
    /// picture of its own.
    func testHeIsHalfHisSize() throws {
        let poses = MascotState.Activity.allCases
        let pictures = try poses.map { try XCTUnwrap(HalfTopo.still($0)?.dataProvider?.data as Data?) }
        XCTAssertEqual(Set(pictures).count, poses.count)
        let size = UIHostingController(rootView: HalfTopo(pose: .idle)).sizeThatFits(in: CGSize(width: 400, height: 400))
        XCTAssertEqual(size.width, 47, accuracy: 0.5)
        XCTAssertEqual(size.height, 44.5, accuracy: 0.5)
    }
}
