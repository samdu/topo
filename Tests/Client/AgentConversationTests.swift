import TopoCore
import XCTest
@testable import Topo

/// An agent's transcript read as a conversation, over lines shaped as Claude Code 2.1.358 writes them.
final class AgentConversationTests: XCTestCase {
    private func read(_ lines: [String], about: String = "{}") -> [AgentConversation.Part.Kind] {
        AgentConversation(Data(lines.joined(separator: "\n").utf8), about: about).parts.map(\.kind)
    }

    private func said(_ text: String, _ id: String) -> String {
        #"{"type":"assistant","isSidechain":true,"message":{"id":"\#(id)","content":[{"type":"text","text":"\#(text)"}]}}"#
    }

    private func called(_ id: String, _ command: String, message: String = "m") -> String {
        #"{"type":"assistant","isSidechain":true,"message":{"id":"\#(message)","content":[{"type":"tool_use","id":"\#(id)","name":"Bash","input":{"command":"\#(command)"}}]}}"#
    }

    private func answered(_ id: String, _ text: String, error: Bool = false) -> String {
        #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"\#(id)","content":"\#(text)","is_error":\#(error)}]}}"#
    }

    func testItIsWhatWasAskedAndSaidWithTheCallsBetweenFolded() throws {
        let parts = read([
            #"{"type":"user","message":{"role":"user","content":"Make a packing list."}}"#,
            #"{"type":"attachment","attachment":{"type":"environment","text":"not said"}}"#,
            #"{"type":"assistant","message":{"id":"m1","content":[{"type":"thinking","thinking":""}]}}"#,
            said("On it.", "m1"), called("t1", "ls"), called("t2", "cat x"), answered("t2", "no such file", error: true), answered("t1", "a"),
            said("Done.", "m2"),
            #"{"type":"user","isMeta":true,"origin":{"kind":"coordinator"},"message":{"role":"user","content":"The coordinator sent a message while you were working:\nAdd a hat.\n\nAddress this before completing your current task."}}"#,
            #"{"type":"user","isCompactSummary":true,"message":{"role":"user","content":"This session is being continued."}}"#,
            #"{"type":"user","isMeta":true,"origin":{"kind":"task-notification"},"message":{"role":"user","content":"a task ended"}}"#,
            #"{"type":"user","isMeta":true,"message":{"role":"user","content":"a note of its own"}}"#,
            #"{"type":"attachment","attachment":{"type":"queued_command","prompt":"And a scarf."}}"#,
            #"{"type":"attachment","attachment":{"type":"queued_command","prompt":"<task-notification>x</task-notification>"}}"#,
            said("Added.", "m3"), #"{"type":"assis"#,
        ])
        XCTAssertEqual(parts.count, 7, "\(parts)")
        guard parts.count == 7, case .did(let steps) = parts[2] else { return XCTFail("\(parts)") }
        XCTAssertEqual([parts[0], parts[1], parts[3], parts[4], parts[5], parts[6]],
                       [.asked("Make a packing list."), .said("On it."), .said("Done."), .asked("Add a hat."), .asked("And a scarf."), .said("Added.")])
        XCTAssertEqual(steps.map(\.id), ["t1", "t2"])
        XCTAssertEqual(steps.map { $0.outcome?.ok }, [true, false])
        XCTAssertEqual(steps.first?.outcome?.text, "a")
    }

    /// A fork's begins in the middle of the conversation it came from: what it was asked is in the
    /// call that made it.
    func testAForkWasAskedWhatItsCallSays() {
        let parts = read([
            #"{"type":"fork-context-ref","agentId":"a1"}"#,
            #"{"type":"assistant","message":{"id":"m0","content":[{"type":"tool_use","id":"t0","name":"Agent","input":{"description":"things/packing: a list","prompt":"Make the list we spoke of."}}]}}"#,
            answered("t0", "Fork started"), said("Done.", "m1"),
        ], about: #"{"isFork":true,"toolUseId":"t0"}"#)
        XCTAssertEqual(parts, [.asked("Make the list we spoke of."), .said("Done.")])
    }
}
