import XCTest
import TopoCore
@testable import TopoUserland

/// The stream-json parser over what Claude Code 2.1.278 wrote in the guest (recorded, then its
/// session ids, message ids and signatures redacted), and over lines it must not trust.
final class StreamJSONTests: XCTestCase {
    private func events(_ name: String) throws -> [StreamEvent] {
        try Recording.lines(name).flatMap(StreamJSON.events(in:))
    }

    /// A turn recorded from the guest's launch on Claude Code 2.1.316 (`ClaudeLauncher`'s
    /// arguments, `--thinking-display summarized`): the thinking block carries words, and none of
    /// them reach what is written or the reply, which are the text deltas and text blocks alone.
    func testASummarizedThoughtIsNeitherWrittenNorReplied() throws {
        let events = try events("thinking-summarized")
        let written = events.compactMap { if case .writing(let text) = $0 { return text } else { return nil } }.joined()
        let replied = events.compactMap { if case .text(let text, _) = $0 { return text } else { return nil } }
        XCTAssertEqual(written, "No, 391 is not prime: 17 × 23 = 391.")
        XCTAssertEqual(replied, ["No, 391 is not prime: 17 × 23 = 391."])
        XCTAssertTrue(events.contains(.thinking))
        let thoughts = events.compactMap { if case .thought(let text) = $0 { return text } else { return nil } }
        XCTAssertEqual(thoughts.count, 1, "the thinking block is one thought")
        XCTAssertTrue(thoughts.first?.hasPrefix("I'm checking whether 391 is prime by testing divisors") == true,
                      "the thought carries the summary's words")
        XCTAssertFalse(written.contains("divisors"))
    }

    func testARecordedTwoTurnSessionReadsAsItsTurns() throws {
        let events = try events("two-turns")
        let session = "00000000-0000-4000-8000-000000000001"
        let started = events.filter { if case .started = $0 { return true } else { return false } }
        XCTAssertEqual(started, Array(repeating: .started(session: session, model: "claude-haiku-4-5-20251001"), count: 2),
                       "init comes once per turn, naming the model")
        XCTAssertTrue(events.contains(.toolUse(name: "Bash", id: "toolREDACTED")))
        let results = events.compactMap { if case .result(let result) = $0 { return result } else { return nil } }
        XCTAssertEqual(results.count, 2)
        XCTAssertTrue(results.allSatisfy { !$0.isError && $0.subtype == "success" && $0.session == session })
        XCTAssertEqual(results.last?.text, "marmalade")
        XCTAssertTrue(events.contains { if case .text("marmalade", message: .some) = $0 { true } else { false } })
        let usage = events.compactMap { if case .usage(let usage) = $0 { return usage } else { return nil } }
        XCTAssertFalse(usage.isEmpty)
        XCTAssertTrue(usage.allSatisfy { $0.model == "claude-haiku-4-5-20251001" && $0.context > 0 })
        XCTAssertFalse(events.contains { if case .malformed = $0 { return true } else { return false } },
                       "a line Claude Code wrote was read as malformed")
        // What the app does not read is named, not dropped silently.
        XCTAssertTrue(events.contains(.other("system/thinking_tokens")))
        XCTAssertTrue(events.contains(.other("rate_limit_event")))
        // The Bash call's result, recorded before the guest had a shell: an error, with Claude
        // Code's words for it.
        XCTAssertTrue(events.contains(.toolResult(isError: true, text: "No suitable shell found. Claude CLI requires a Posix shell "
                                                  + "environment. Please ensure you have a valid shell installed and the SHELL "
                                                  + "environment variable set.", id: "toolu_REDACTED")))
    }

    /// A tool's result, as a string or as text blocks, an error or not; a `user` message with no
    /// tool result in it is named and not read.
    func testAToolResultCarriesItsTextAndWhetherItFailed() {
        func line(_ content: String, _ extra: String = "") -> String {
            #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t","content":"# + content + extra + "}]}}"
        }
        XCTAssertEqual(StreamJSON.events(in: line(#""topo-42\n""#)), [.toolResult(isError: false, text: "topo-42\n", id: "t")])
        XCTAssertEqual(StreamJSON.events(in: line(#""nope""#, #","is_error":true"#)), [.toolResult(isError: true, text: "nope", id: "t")])
        XCTAssertEqual(StreamJSON.events(in: line(#"[{"type":"text","text":"a"},{"type":"image"},{"type":"text","text":"b"}]"#)),
                       [.toolResult(isError: false, text: "a\nb", id: "t")])
        XCTAssertEqual(StreamJSON.events(in: #"{"type":"user","message":{"role":"user","content":"hello"}}"#), [.other("user")])
    }

    /// A turn that searched, wrote a note, wrote code, read, edited and ran a command, recorded in
    /// the guest from Claude Code 2.1.278 and redacted the same way. A file tool carries the file
    /// it names and nothing else of its input; no other tool carries a path; every thinking block
    /// is an event, in order with the tools.
    func testARecordedToolTurnNamesTheFilesItWroteAndThatItThought() throws {
        let events = try events("tool-turn")
        let tools = events.compactMap { event -> StreamEvent? in
            switch event {
            case .toolUse, .thinking: event
            default: nil
            }
        }
        XCTAssertEqual(tools, [
            .thinking, .toolUse(name: "WebSearch", id: "toolu_redacted0001"),
            .thinking, .toolUse(name: "Write", path: "/root/memory/capital.md", id: "toolu_redacted0003"),
            .thinking, .toolUse(name: "Write", path: "/root/work/capital.py", id: "toolu_redacted0004"),
            .thinking, .toolUse(name: "Read", id: "toolu_redacted0005"),
            .thinking, .toolUse(name: "Edit", path: "/root/memory/capital.md", id: "toolu_redacted0006"),
            .thinking, .toolUse(name: "Bash", id: "toolu_redacted0007"),
            .thinking,
        ])
        XCTAssertFalse(events.contains { if case .malformed = $0 { return true } else { return false } })
        guard case .result(let result)? = events.last else { return XCTFail("no result at the end") }
        XCTAssertFalse(result.isError)
    }

    /// The two-turn recording's thinking blocks are events too.
    func testTheTwoTurnRecordingThinksBeforeEachAnswer() throws {
        XCTAssertEqual(try events("two-turns").filter { $0 == .thinking }.count, 3)
    }

    /// Only the file tools' own key is read, and a path of any other type is none.
    func testOnlyAFileToolsOwnKeyIsItsPath() {
        func tool(_ name: String, _ input: String) -> [StreamEvent] {
            StreamJSON.events(in: #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"\#(name)","input":\#(input)}]}}"#)
        }
        XCTAssertEqual(tool("NotebookEdit", #"{"notebook_path":"/a.ipynb","new_source":"x"}"#),
                       [.toolUse(name: "NotebookEdit", path: "/a.ipynb")])
        XCTAssertEqual(tool("MultiEdit", #"{"file_path":"/b.swift","edits":[]}"#), [.toolUse(name: "MultiEdit", path: "/b.swift")])
        XCTAssertEqual(tool("Read", #"{"file_path":"/c.md"}"#), [.toolUse(name: "Read")], "Read writes nothing")
        XCTAssertEqual(tool("Write", #"{"file_path":7}"#), [.toolUse(name: "Write")])
        XCTAssertEqual(tool("Write", #"{"path":"/d.md"}"#), [.toolUse(name: "Write")])
        XCTAssertEqual(StreamJSON.events(in: #"{"type":"assistant","message":{"content":[{"type":"redacted_thinking","data":"x"}]}}"#),
                       [.thinking, .thought(nil)])
    }

    func testTheFailedResumeIsAnErrorResult() throws {
        let events = try events("resume-failed")
        guard case .result(let result)? = events.first, events.count == 1 else { return XCTFail("\(events)") }
        XCTAssertTrue(result.isError)
        XCTAssertEqual(result.subtype, "error_during_execution")
        XCTAssertEqual(result.session, "00000000-0000-4000-8000-000000000002")
    }

    func testLinesThatAreNotEventsAreMalformedAndNothingElse() {
        XCTAssertEqual(StreamJSON.events(in: "Error: something went wrong"), [.malformed("Error: something went wrong")])
        XCTAssertEqual(StreamJSON.events(in: "[1,2,3]"), [.malformed("[1,2,3]")])
        XCTAssertEqual(StreamJSON.events(in: #"{"subtype":"init","session_id":"x"}"#),
                       [.malformed(#"{"subtype":"init","session_id":"x"}"#)], "no type")
        XCTAssertEqual(StreamJSON.events(in: #"{"type":"system","subtype":"init"}"#),
                       [.malformed(#"{"type":"system","subtype":"init"}"#)], "an init naming no session")
        XCTAssertEqual(StreamJSON.events(in: #"{"type":"assistant","message":"text"}"#),
                       [.malformed(#"{"type":"assistant","message":"text"}"#)])
        XCTAssertEqual(StreamJSON.events(in: #"{"type":"result""#), [.malformed(#"{"type":"result""#)], "cut short")
        XCTAssertEqual(StreamJSON.events(in: ""), [])
        XCTAssertEqual(StreamJSON.events(in: "   "), [])
        let long = String(repeating: "x", count: 500)
        XCTAssertEqual(StreamJSON.events(in: long), [.malformed(String(repeating: "x", count: 200) + "…")])
    }

    /// A text block carries the id of the message it is a block of, which is what tells one
    /// message's words from the next's.
    func testATextBlockNamesItsMessage() {
        let line = #"{"type":"assistant","parent_tool_use_id":null,"message":{"id":"msg_1","model":"claude-haiku-4-5","content":[{"type":"text","text":"Let me look."},{"type":"tool_use","name":"Bash","input":{}}]}}"#
        XCTAssertEqual(StreamJSON.events(in: line), [.text("Let me look.", message: "msg_1"), .toolUse(name: "Bash")])
        XCTAssertEqual(StreamJSON.events(in: #"{"type":"assistant","message":{"content":[{"type":"text","text":"x"}]}}"#),
                       [.text("x", message: nil)])
    }

    /// A sub-agent's message is written inside a tool call of the turn's (`parent_tool_use_id`),
    /// and an error is written by Claude Code in the model's place: neither is the reply's
    /// words, whole or a piece at a time, though what a sub-agent does is still seen.
    func testASubagentsWordsAndASyntheticMessageAreNoTextOfTheReply() {
        let subagent = #"{"type":"assistant","parent_tool_use_id":"toolu_1","message":{"id":"msg_s","model":"claude-haiku-4-5","content":[{"type":"thinking","thinking":""},{"type":"text","text":"sub-agent words"},{"type":"tool_use","name":"Read","input":{}}]}}"#
        XCTAssertEqual(StreamJSON.events(in: subagent), [.thinking, .toolUse(name: "Read")])
        // A sub-agent's request is seen, as a request of its own and no message of the reply's.
        XCTAssertEqual(StreamJSON.events(in: #"{"type":"stream_event","parent_tool_use_id":"toolu_1","event":{"type":"message_start","message":{}}}"#),
                       [.requestBegan(subagent: true, tokens: 0)])
        for event in [#"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"sub"}}"#] {
            XCTAssertEqual(StreamJSON.events(in: #"{"type":"stream_event","parent_tool_use_id":"toolu_1","event":\#(event)}"#),
                           [.other("stream_event")], event)
            XCTAssertNotEqual(StreamJSON.events(in: #"{"type":"stream_event","parent_tool_use_id":null,"event":\#(event)}"#),
                              [.other("stream_event")], event)
        }
        let synthetic = #"{"type":"assistant","message":{"id":"x","model":"<synthetic>","content":[{"type":"text","text":"API Error: 500"}]}}"#
        XCTAssertEqual(StreamJSON.events(in: synthetic), [])
        let error = #"{"type":"assistant","isApiErrorMessage":true,"message":{"id":"x","model":"claude-haiku-4-5","content":[{"type":"text","text":"API Error: 500"}]}}"#
        XCTAssertEqual(StreamJSON.events(in: error), [])
    }

    func testAMessageAsItIsWrittenIsItsTextAPieceAtATime() {
        XCTAssertEqual(StreamJSON.events(in: #"{"type":"stream_event","event":{"type":"message_start","message":{}}}"#),
                       [.writingBegan, .requestBegan(subagent: false, tokens: 0)])
        XCTAssertEqual(StreamJSON.events(in: #"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Twel"}}}"#),
                       [.writing("Twel")])
        // A tool's input as it is written, and thinking, are not the reply's text.
        XCTAssertEqual(StreamJSON.events(in: #"{"type":"stream_event","event":{"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"{"}}}"#),
                       [.other("stream_event")])
        XCTAssertEqual(StreamJSON.events(in: #"{"type":"stream_event","event":{"type":"content_block_stop","index":0}}"#),
                       [.other("stream_event")])
    }

    /// A tool call begun in a message of the turn's own ends that message's words; a text or
    /// thinking block begun is nothing, and a sub-agent's tool call is none of the turn's. The
    /// first line is as Claude Code 2.1.323 wrote it, after the message's last text delta and
    /// before the tool's input.
    func testAToolCallBegunIsReadOnlyForTheTurnsOwnMessage() {
        let start = #"{"type":"stream_event","event":{"type":"content_block_start","index":1,"content_block":{"type":"tool_use","id":"toolu_01LXN2XHpLbpMcgNaJQLcRY9","name":"Bash","input":{},"caller":{"type":"direct"}}},"session_id":"7da5fae3-44af-4870-bee0-24caa939026f","parent_tool_use_id":null,"uuid":"4d48f027-9165-4d08-b5aa-9c3a29a98a9b","api_message_id":"msg_011Ch1USbog3MQH4DHWUMpCR"}"#
        XCTAssertEqual(StreamJSON.events(in: start), [.toolCallBegan])
        let subagent = #"{"type":"stream_event","event":{"type":"content_block_start","index":1,"content_block":{"type":"tool_use","id":"toolu_2","name":"Bash","input":{}}},"parent_tool_use_id":"toolu_0"}"#
        XCTAssertEqual(StreamJSON.events(in: subagent), [.other("stream_event")])
        let text = #"{"type":"stream_event","event":{"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}},"parent_tool_use_id":null}"#
        XCTAssertEqual(StreamJSON.events(in: text), [.other("stream_event")])
    }

    /// Each model request is marked from the stream, nothing of the app's being between Claude Code
    /// and Anthropic: its answer's start with the context it was sent (as Claude Code 2.1.316 wrote
    /// it), its end, and a retry with its status.
    func testAModelRequestIsReadFromItsStreamEvents() {
        let start = #"{"type":"stream_event","event":{"type":"message_start","message":{"model":"claude-haiku-5-5","id":"msg_1","type":"message","role":"assistant","content":[],"stop_reason":null,"usage":{"input_tokens":3,"cache_creation_input_tokens":412,"cache_read_input_tokens":12890,"output_tokens":1,"service_tier":"standard"}}},"session_id":"s","parent_tool_use_id":null,"uuid":"u"}"#
        XCTAssertEqual(StreamJSON.events(in: start), [.writingBegan, .requestBegan(subagent: false, tokens: 13305)])
        XCTAssertEqual(StreamJSON.events(in: #"{"type":"stream_event","event":{"type":"message_stop"},"parent_tool_use_id":null}"#),
                       [.requestEnded(subagent: false)])
        XCTAssertEqual(StreamJSON.events(in: #"{"type":"stream_event","event":{"type":"message_stop"},"parent_tool_use_id":"toolu_1"}"#),
                       [.requestEnded(subagent: true)])
        XCTAssertEqual(StreamJSON.events(in: #"{"type":"system","subtype":"api_retry","attempt":2,"max_retries":10,"retry_delay_ms":1200,"error_status":529,"error":"overloaded"}"#),
                       [.retry(attempt: 2, status: 529)])
        XCTAssertEqual(StreamJSON.events(in: #"{"type":"system","subtype":"api_retry","attempt":1,"error_status":null,"error":"connection"}"#),
                       [.retry(attempt: 1, status: nil)])
    }

    func testAnUnknownEventIsNamedAndNotRead() {
        XCTAssertEqual(StreamJSON.events(in: #"{"type":"stream_event","event":{"type":"content_block_delta"}}"#),
                       [.other("stream_event")])
        XCTAssertEqual(StreamJSON.events(in: #"{"type":"system","subtype":"compact_boundary"}"#),
                       [.other("system/compact_boundary")])
    }

    /// The lines 2.1.285 wrote in the guest for `/compact` and for a compaction at its threshold.
    func testACompactBoundaryIsRead() {
        let manual = #"{"type":"system","subtype":"compact_boundary","session_id":"S1","compact_metadata":{"trigger":"manual","pre_tokens":31502,"post_tokens":1471,"duration_ms":14021}}"#
        let auto = #"{"type":"system","subtype":"compact_boundary","session_id":"S1","compact_metadata":{"trigger":"auto","pre_tokens":36237,"post_tokens":4386}}"#
        XCTAssertEqual(StreamJSON.events(in: manual), [.compacted(.init(trigger: "manual", pre: 31_502, post: 1_471))])
        XCTAssertEqual(StreamJSON.events(in: auto), [.compacted(.init(trigger: "auto", pre: 36_237, post: 4_386))])
        // Its statuses are not events of a turn, save the one saying it failed.
        XCTAssertEqual(StreamJSON.events(in: #"{"type":"system","subtype":"status","status":"compacting"}"#), [.other("system/status")])
        XCTAssertEqual(StreamJSON.events(in: #"{"type":"system","subtype":"status","status":null,"compact_result":"success"}"#), [.other("system/status")])
        XCTAssertEqual(StreamJSON.events(in: #"{"type":"system","subtype":"status","status":null,"compact_result":"failed","compact_error":"too_few_groups"}"#),
                       [.compactFailed("too_few_groups")])
        // The result that ends `/compact` has no words, and is not an error.
        guard case .result(let ended)? = StreamJSON.events(in: #"{"type":"result","subtype":"success","is_error":false,"result":"","num_turns":0,"session_id":"S1","modelUsage":{"claude-haiku-4-5-20251001":{"contextWindow":200000}}}"#).first else {
            return XCTFail("the result was not read")
        }
        XCTAssertFalse(ended.isError)
        XCTAssertEqual(ended.window, 200_000)
    }

    /// The threshold is the launcher's: the window always, the percent when one is set, and
    /// neither is the callback's to say.
    func testNoThresholdLeavesTheVariableOut() async throws {
        let launcher = ClaudeLauncher { [ClaudeLauncher.compactAtVariable: "3", ClaudeLauncher.compactWindowVariable: "100000", "CLAUDE_CODE_OAUTH_TOKEN": "t"] }
        let own = try await launcher.launchEnvironment(compactAt: nil)
        XCTAssertNil(own[ClaudeLauncher.compactAtVariable], "Claude Code's own threshold was written as a number")
        XCTAssertEqual(own[ClaudeLauncher.compactWindowVariable], "1000000")
        let set = try await launcher.launchEnvironment(compactAt: 60)
        XCTAssertEqual(set[ClaudeLauncher.compactAtVariable], "60")
        XCTAssertEqual(set[ClaudeLauncher.compactWindowVariable], "1000000")
        XCTAssertEqual(ClaudeLauncher.compactAtVariable, "CLAUDE_AUTOCOMPACT_PCT_OVERRIDE")
        XCTAssertEqual(ClaudeLauncher.compactWindowVariable, "CLAUDE_CODE_AUTO_COMPACT_WINDOW")
    }

    /// The threads variable is set to `1` under the name the session gives, and under no name
    /// anything else of the launch sets: not one the callback supplies (a base URL, a
    /// token), not one of the guest's, and not one of the launcher's own, which keep their own
    /// values. None given sets none.
    func testTheThreadsVariableIsSetOnlyWhereNothingElseIs() async throws {
        let launcher = ClaudeLauncher { ["ANTHROPIC_BASE_URL": "http://127.0.0.1:1", "CLAUDE_CODE_OAUTH_TOKEN": "t"] }
        let on = try await launcher.launchEnvironment(threads: "CLAUDE_CODE_TETHER_LIVE")
        XCTAssertEqual(on["CLAUDE_CODE_TETHER_LIVE"], "1")
        let off = try await launcher.launchEnvironment(threads: nil)
        XCTAssertNil(off["CLAUDE_CODE_TETHER_LIVE"])
        // On lets Claude Code's nonessential traffic out, which its threads need (#782); off keeps
        // it shut, and error reports stay off either way.
        XCTAssertNil(on[ClaudeLauncher.nonessentialVariable])
        XCTAssertEqual(off[ClaudeLauncher.nonessentialVariable], "1")
        XCTAssertEqual(on["DISABLE_ERROR_REPORTING"], "1")
        XCTAssertEqual(off["DISABLE_ERROR_REPORTING"], "1")
        // Everything else is the same, key and value, but the launch's own id.
        var rest = on
        rest["CLAUDE_CODE_TETHER_LIVE"] = nil
        var offRest = off
        offRest[ClaudeLauncher.nonessentialVariable] = nil
        rest[ClaudeLauncher.launchVariable] = nil
        offRest[ClaudeLauncher.launchVariable] = nil
        XCTAssertEqual(rest, offRest, "the variable changed more than itself and the nonessential traffic")
        for taken in ["ANTHROPIC_BASE_URL", "CLAUDE_CODE_OAUTH_TOKEN", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC", "HOME"] {
            let environment = try await launcher.launchEnvironment(threads: taken)
            XCTAssertEqual(environment[taken], off[taken], "\(taken) was replaced by the threads variable")
            // A name that is taken asks for no threads, so the launch keeps today's posture.
            XCTAssertEqual(environment[ClaudeLauncher.nonessentialVariable], "1", "\(taken) let the nonessential traffic out")
        }
        // The launcher's own keys keep their values, and asking for threads under one asks for none.
        for own in ["HOME", "IS_SANDBOX", ClaudeLauncher.compactWindowVariable, ClaudeLauncher.launchVariable] {
            let environment = try await launcher.launchEnvironment(threads: own)
            XCTAssertNotNil(environment[own], own)
            if own != "IS_SANDBOX" { XCTAssertNotEqual(environment[own], "1", "\(own), the launcher's own, was set to 1") }
            XCTAssertEqual(environment[ClaudeLauncher.nonessentialVariable], "1", "\(own) let the nonessential traffic out")
        }
        for cleared in [ClaudeLauncher.compactAtVariable, ClaudeLauncher.timingVariable, ClaudeLauncher.noteVariable, ClaudeLauncher.noteMarkVariable] {
            let environment = try await launcher.launchEnvironment(threads: cleared)
            XCTAssertNil(environment[cleared], "\(cleared), which the launcher leaves out here, was set")
            XCTAssertEqual(environment[ClaudeLauncher.nonessentialVariable], "1", "\(cleared) let the nonessential traffic out")
        }
    }

    /// A timed run's result says how the turn's time to its first request was spent: numbers and
    /// phase names, the largest phase first, and nothing else of the line in the mark's words.
    func testAResultsTimingIsReadAsNumbers() throws {
        let line = #"{"type":"result","subtype":"success","is_error":false,"result":"the person's words","session_id":"S1","time_to_request_ms":2950,"time_to_request_cpu_ms":2711,"time_to_request_from_spawn_ms":11042,"time_to_request_phases_ms":{"system_prompt":1200,"other":50,"tool_schema_build":1700,"bad name":3}}"#
        guard case .result(let result)? = StreamJSON.events(in: line).first else { return XCTFail("the result was not read") }
        let timing = try XCTUnwrap(result.timing)
        XCTAssertEqual(timing, .init(toRequest: 2950, cpu: 2711, fromSpawn: 11042,
                                     phases: ["system_prompt": 1200, "other": 50, "tool_schema_build": 1700, "bad name": 3]))
        XCTAssertEqual(timing.words, "request=2950 cpu=2711 spawn=11042 phases=tool_schema_build:1700,system_prompt:1200,other:50")
        // An ordinary result carries none.
        guard case .result(let plain)? = StreamJSON.events(in: #"{"type":"result","subtype":"success","result":"ok"}"#).first else { return XCTFail() }
        XCTAssertNil(plain.timing)
        XCTAssertEqual(StreamEvent.TurnResult.Timing(toRequest: 7).words, "request=7")
    }

    /// Only a timed run asks Claude Code for its timing, and the callback cannot ask for it.
    func testTimingIsAskedForOnlyInATimedRun() async throws {
        let launcher = ClaudeLauncher { [ClaudeLauncher.timingVariable: "1"] }
        XCTAssertFalse(Perf.recording)
        let environment = try await launcher.launchEnvironment()
        XCTAssertNil(environment[ClaudeLauncher.timingVariable])
        XCTAssertEqual(ClaudeLauncher.timingVariable, "CLAUDE_CODE_EMIT_STARTUP_TIMING")
    }

    func testAResultWithNoIsErrorIsAnErrorUnlessItSaysSuccess() {
        guard case .result(let failed)? = StreamJSON.events(in: #"{"type":"result","subtype":"error_max_turns"}"#).first,
              case .result(let fine)? = StreamJSON.events(in: #"{"type":"result","subtype":"success","result":"ok"}"#).first
        else { return XCTFail() }
        XCTAssertTrue(failed.isError)
        XCTAssertFalse(fine.isError)
    }

    func testTheTurnWrittenIsAUserMessage() throws {
        let line = StreamJSON.userTurn("say \"hi\"\nplease")
        XCTAssertFalse(line.contains("\n"), "a turn must be one line")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        XCTAssertEqual(object["type"] as? String, "user")
        let message = try XCTUnwrap(object["message"] as? [String: Any])
        XCTAssertEqual(message["role"] as? String, "user")
        XCTAssertEqual(message["content"] as? String, "say \"hi\"\nplease")
    }

    /// How many tasks Claude Code has running in the background is read, and nothing of what they are.
    func testBackgroundTasksAreCountedAndNotRead() {
        let running = #"{"type":"system","subtype":"background_tasks_changed","tasks":[{"task_id":"b1","task_type":"local_bash","description":"log the person's heart rate"},{"task_id":"a1","task_type":"local_agent","description":"look up their doctor"},{"task_id":"w1","task_type":"local_workflow"}],"session_id":"s"}"#
        XCTAssertEqual(StreamJSON.events(in: running), [.backgroundTasks(3, agents: 2)])
        XCTAssertEqual(StreamJSON.events(in: #"{"type":"system","subtype":"background_tasks_changed","tasks":[]}"#), [.backgroundTasks(0, agents: 0)])
        XCTAssertEqual(StreamJSON.events(in: #"{"type":"system","subtype":"background_tasks_changed"}"#),
                       [.other("system/background_tasks_changed")])
    }

    /// An input echoed as its turn begins names the input by its uuid; a replayed line with no uuid
    /// names none, and a tool's result, which is a `user` line too, is read as before.
    func testAnEchoedInputIsReadAsReceived() throws {
        let events = try events("notice-before-turn")
        XCTAssertEqual(events.compactMap { if case .received(let id) = $0 { return id } else { return nil } },
                       ["22222222-2222-4222-8222-222222222222"])
        let results = events.compactMap { if case .result(let result) = $0 { return result.text } else { return nil } }
        XCTAssertEqual(results, ["Background task completed successfully.", "PONG"],
                       "the recording is the order #447 needs: the notice's result first")
        XCTAssertEqual(StreamJSON.events(in: #"{"type":"user","isReplay":true,"message":{"role":"user","content":"hi"}}"#),
                       [.other("user/replay")])
        XCTAssertEqual(StreamJSON.events(in: #"{"type":"user","uuid":"u","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t","content":"ok"}]}}"#),
                       [.toolResult(isError: false, text: "ok", id: "t")])
    }

    func testClaudeCodesArguments() {
        XCTAssertEqual(ClaudeLauncher.arguments(model: "claude-haiku-4-5-20251001", resume: nil),
                       ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                        "--include-partial-messages", "--replay-user-messages", "--thinking-display", "summarized",
                        "--dangerously-skip-permissions",
                        "--disallowedTools", "SendToProject,SendToProjectContext",
                        "--model", "claude-haiku-4-5-20251001", "--settings", ClaudeLauncher.settings(memory: nil)])
        XCTAssertEqual(ClaudeLauncher.arguments(model: nil, resume: "S1").suffix(2), ["--resume", "S1"])
        let launcher = ClaudeLauncher { [:] }
        XCTAssertEqual(Array(launcher.commandLine(resume: nil, model: nil).prefix(4)),
                       ["-c", "cd \"$HOME\" && exec \"$@\"", "sh", "/usr/local/bin/claude"])
    }

    /// What a conversation is told of its time, its memory and a cut is told by a SessionStart
    /// hook given on every launch, not appended to the system prompt, which a resumed conversation
    /// never sends again: on `startup`, `resume`, `compact` and `clear`, its command saying the memory the
    /// launch was asked to say. The prompts are in the command, an argument, so nothing the
    /// resident starts inherits them; the note and its mark are the launcher's in the environment.
    /// What the command prints is `GuestSessionStartHookTests`'.
    func testEveryLaunchIsToldByASessionStartHook() async throws {
        let noted = ClaudeLauncher.arguments(model: nil, resume: "S1", memory: true)
        XCTAssertFalse(noted.contains("--append-system-prompt"), "\(noted)")
        let settings = try XCTUnwrap(noted.firstIndex(of: "--settings").map { noted[$0 + 1] })
        XCTAssertEqual(settings, ClaudeLauncher.settings(memory: true))
        XCTAssertEqual(noted.suffix(2), ["--resume", "S1"])

        func command(_ memory: Bool?) throws -> String {
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(ClaudeLauncher.settings(memory: memory).utf8)) as? [String: Any])
            let hooks = try XCTUnwrap((json["hooks"] as? [String: Any])?["SessionStart"] as? [[String: Any]])
            XCTAssertEqual(hooks.count, 1)
            XCTAssertEqual(json["autoMemoryEnabled"] as? Bool, false, "Claude Code would keep a memory of its own on this phone")
            XCTAssertEqual(hooks[0]["matcher"] as? String, "startup|resume|compact|clear")
            return try XCTUnwrap((hooks[0]["hooks"] as? [[String: Any]])?.first?["command"] as? String)
        }
        XCTAssertEqual(try command(true), ClaudeLauncher.hookCommand(memory: true))
        XCTAssertEqual(try command(false), ClaudeLauncher.hookCommand(memory: false))
        XCTAssertEqual(try command(nil), ClaudeLauncher.hookCommand(memory: nil))
        XCTAssertEqual(ClaudeLauncher.noteMark("cut"), ClaudeLauncher.noteMark("cut"))
        XCTAssertNotEqual(ClaudeLauncher.noteMark("cut at 1"), ClaudeLauncher.noteMark("cut at 2"))

        let launcher = ClaudeLauncher { [ClaudeLauncher.noteVariable: "supplied"] }
        let told = try await launcher.launchEnvironment(note: "cut")
        XCTAssertEqual(told[ClaudeLauncher.noteVariable], "cut")
        XCTAssertEqual(told[ClaudeLauncher.noteMarkVariable], ClaudeLauncher.noteMark("cut"))
        let untold = try await launcher.launchEnvironment()
        XCTAssertNil(untold[ClaudeLauncher.noteVariable], "a note the callback supplied was told")
        XCTAssertNil(untold[ClaudeLauncher.noteMarkVariable])
        let ids = [told[ClaudeLauncher.launchVariable], untold[ClaudeLauncher.launchVariable]]
        XCTAssertEqual(ids.compactMap { $0.flatMap(UUID.init(uuidString:)) }.count, 2, "\(ids)")
        XCTAssertNotEqual(ids[0], ids[1], "two launches shared an id, so their tellings can be the same bytes")
        XCTAssertFalse(untold.values.contains { $0.contains("Obsidian vault") || $0.contains("You run inside Topo") },
                       "a prompt reached the environment, which what the resident starts inherits")
    }

    /// The memory line says whether the vault is mounted, and that it stands over what a
    /// conversation was told of it before; the time line says the process is ended with what it
    /// started.
    func testTheMemoryLineSaysWhetherTheVaultIsMounted() {
        let mounted = ClaudeLauncher.memoryPrompt(mounted: true)
        XCTAssertTrue(mounted.contains("/home/topo/memory"), mounted)
        XCTAssertTrue(mounted.contains("relative paths"), mounted)
        let unreachable = ClaudeLauncher.memoryPrompt(mounted: false)
        XCTAssertTrue(unreachable.contains("cannot be reached"), unreachable)
        for line in [mounted, unreachable] {
            XCTAssertTrue(line.hasSuffix("over anything said of it earlier in this conversation."), line)
        }
        XCTAssertTrue(ClaudeLauncher.timePrompt.contains("background commands included"))
        XCTAssertEqual(ClaudeLauncher.memory, ClaudeLauncher.home + "/memory")
    }

    /// The bypass is set only by the resident's launcher: its command line carries the flag and
    /// its environment `IS_SANDBOX=1`, which Claude Code needs to bypass as root. Whatever the
    /// resident starts inherits the environment, so `IS_SANDBOX`, by design; the flag is an
    /// argument and is not inherited. No other launch path sets either: the environment
    /// the app's other guest programs are given (`Guest.environment`, which `Guest.run` defaults to
    /// and the debug userland command builds on) carries neither.
    func testOnlyTheResidentsLauncherSetsTheBypass() async throws {
        let launcher = ClaudeLauncher { ["ANTHROPIC_BASE_URL": "http://127.0.0.1:4242"] }
        XCTAssertTrue(launcher.commandLine(resume: "S1", model: nil).contains("--dangerously-skip-permissions"))
        let environment = try await launcher.launchEnvironment()
        XCTAssertEqual(environment["IS_SANDBOX"], "1")
        XCTAssertEqual(environment["HOME"], ClaudeLauncher.home)
        XCTAssertEqual(environment["ANTHROPIC_BASE_URL"], "http://127.0.0.1:4242")
        XCTAssertNil(Guest.environment["IS_SANDBOX"], "a launch path besides the resident's sets IS_SANDBOX")
    }

    /// The launcher's own keys are applied after what the callback supplies, so nothing supplied
    /// turns the sandbox off or moves the home.
    func testTheCallbackCannotOverrideTheLaunchersOwnKeys() async throws {
        let launcher = ClaudeLauncher { ["IS_SANDBOX": "0", "HOME": "/root", "CLAUDE_CODE_OAUTH_TOKEN": "t"] }
        let environment = try await launcher.launchEnvironment()
        XCTAssertEqual(environment["IS_SANDBOX"], "1")
        XCTAssertEqual(environment["HOME"], ClaudeLauncher.home)
        XCTAssertEqual(environment["CLAUDE_CODE_OAUTH_TOKEN"], "t", "what the callback supplies for its own keys stands")
        XCTAssertFalse(Guest.environment.values.contains { $0.contains("dangerously") })
    }
}
