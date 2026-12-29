import Foundation
import Testing
import TopoCore
@testable import TopoMind

@Suite struct MindLaunchTests {
    @Test func takesAllowedPairsAndRefusesTheRest() {
        let taken = MindLaunch.arguments(from: [
            "--channels", "buddy-inbox", "--model", "opus", "--permission-mode", "bypassPermissions",
            "--mcp-config", "--add-dir", "--add-dir", "/tmp/x", "--append-system-prompt", "", "stray",
        ])
        #expect(taken == ["--channels", "buddy-inbox", "--add-dir", "/tmp/x"])
    }

    @Test func developmentChannelsComeLastEachNameAnArgument() {
        let taken = MindLaunch.arguments(from: [
            "--dangerously-load-development-channels", "server:buddy-inbox server:other --model", "--add-dir", "/tmp/x",
        ])
        #expect(taken == ["--add-dir", "/tmp/x", "--dangerously-load-development-channels", "server:buddy-inbox", "server:other"])
    }

    @Test func aMissingOrMisshapenFileAddsNothing() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "launch-\(UUID().uuidString).json")
        #expect(MindLaunch.arguments(at: file).isEmpty)
        try Data("[1,2]".utf8).write(to: file)
        #expect(MindLaunch.arguments(at: file).isEmpty)
        try Data(#"{"arguments":["--add-dir","/tmp/y"]}"#.utf8).write(to: file)
        #expect(MindLaunch.arguments(at: file) == ["--add-dir", "/tmp/y"])
        try FileManager.default.removeItem(at: file)
    }
}

@Suite struct MindStreamActivityTests {
    @Test func aToolCallSaysItsNameAWrittenFileItsIdSummaryAndInput() {
        let line = #"{"type":"assistant","message":{"id":"m","content":[{"type":"thinking","thinking":"secret"},{"type":"tool_use","id":"toolu_w","name":"Write","input":{"file_path":"/a/b.swift","content":"x"}},{"type":"tool_use","id":"toolu_b","name":"Bash","input":{"command":"ls","description":"List the files"}}]}}"#
        let events = MindStream.events(in: line)
        #expect(events.contains(.thinking))
        #expect(events.contains(.toolUse(name: "Write", path: "/a/b.swift", id: "toolu_w", summary: "b.swift",
                                         input: "file_path: /a/b.swift\ncontent: x")))
        #expect(events.contains(.toolUse(name: "Bash", path: nil, id: "toolu_b", summary: "List the files",
                                         input: "command: ls\ndescription: List the files")))
        // What it thought is the thought's event alone, which the brain keeps and streams no word of.
        #expect(events.contains(.thought("secret")))
        #expect(events.filter { "\($0)".contains("secret") } == [.thought("secret")])
    }

    @Test func aThoughtOfTheTurnsOwnIsItsSummaryWithinTheCapAndASubagentsIsNone() {
        let redacted = #"{"type":"assistant","message":{"id":"m","content":[{"type":"redacted_thinking","data":"x"}]}}"#
        #expect(MindStream.events(in: redacted) == [.thinking, .thought("")])
        let long = String(repeating: "w", count: ToolStep.thoughtMax + 50)
        guard case .thought(let text)? = MindStream.events(in: #"{"type":"assistant","message":{"id":"m","content":[{"type":"thinking","thinking":"\#(long)"}]}}"#).last else {
            Issue.record("no thought"); return
        }
        #expect(text.count <= ToolStep.thoughtMax && text.count > ToolStep.thoughtMax - 50)
        #expect(ToolStep.thought(["thinking": long]) == text, "the reader the phone's guest keeps a thought by")
        let sub = #"{"type":"assistant","parent_tool_use_id":"t1","message":{"id":"m","content":[{"type":"thinking","thinking":"theirs"}]}}"#
        #expect(!MindStream.events(in: sub).contains { if case .thought = $0 { true } else { false } })
        let synthetic = #"{"type":"assistant","message":{"id":"m","model":"<synthetic>","content":[{"type":"thinking","thinking":"not the model's"}]}}"#
        #expect(MindStream.events(in: synthetic) == [.thinking])
        // An error Claude Code wrote under the model's own name is not the model's thought either.
        let apiError = #"{"type":"assistant","isApiErrorMessage":true,"message":{"id":"m","model":"claude-opus-5-5","content":[{"type":"thinking","thinking":"not a thought"},{"type":"text","text":"API Error: 529"}]}}"#
        #expect(MindStream.events(in: apiError) == [.thinking])
    }

    @Test func eachToolResultOfTheTurnsOwnIsToldAndASubagentsIsNot() {
        let own = #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"toolu_a","content":"out"},{"type":"tool_result","tool_use_id":"toolu_b","is_error":true,"content":[{"type":"text","text":"bad"},{"type":"image"}]}]}}"#
        let sub = #"{"type":"user","parent_tool_use_id":"t1","message":{"content":[{"type":"tool_result","content":"out"}]}}"#
        #expect(MindStream.events(in: own) == [.toolResult(id: "toolu_a", isError: false, text: "out", size: 3),
                                               .toolResult(id: "toolu_b", isError: true, text: "bad", size: 3)])
        #expect(MindStream.events(in: sub) == [.other("user")])
        let long = String(repeating: "x", count: ToolStep.resultMax + 100)
        guard case .toolResult(_, _, let text, let size)? = MindStream.events(in: #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t","content":"\#(long)"}]}}"#).first else {
            Issue.record("no result"); return
        }
        #expect(text.count <= ToolStep.resultMax && text.count > ToolStep.resultMax - 100 && size == long.utf8.count, "the text is capped and the size is the whole")
    }
}
