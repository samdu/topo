import TopoCore
import XCTest

@testable import Topo

/// A reply cut where its steps happened (`ReplyLayout`): at the paragraph break at or before each
/// step, never inside a code fence, with the steps before any word under the person's turn and
/// those at the end of the words after them.
final class ReplyLayoutTests: XCTestCase {
    private func step(_ id: String, at: Int) -> WorkStep {
        WorkStep(id: id, kind: .call(name: "Bash", summary: id, input: ""), at: at)
    }

    func testAReplyWithNoStepsPastItsFirstWordIsOnePartAsWritten() {
        let text = "One.\n\nTwo."
        let layout = ReplyLayout.of(text, steps: [step("a", at: 0), step("b", at: 0)])
        XCTAssertEqual(layout.lead.map(\.id), ["a", "b"])
        XCTAssertEqual(layout.parts, [.init(text: text, steps: [])])
        XCTAssertFalse(layout.cut)
        XCTAssertEqual(ReplyLayout.of(text, steps: []).parts, [.init(text: text, steps: [])])
    }

    func testAStepIsDrawnAtTheBreakBetweenTheMessagesItFellBetween() {
        let first = "Let me look."
        let text = first + "\n\nFound it.\n\nAll done."
        let second = (first + "\n\nFound it.").count
        let layout = ReplyLayout.of(text, steps: [step("a", at: 0), step("b", at: first.count), step("c", at: first.count),
                                                 step("d", at: second)])
        XCTAssertEqual(layout.lead.map(\.id), ["a"])
        XCTAssertEqual(layout.parts.map(\.text), ["Let me look.", "Found it.", "All done."])
        XCTAssertEqual(layout.parts.map { $0.steps.map(\.id) }, [["b", "c"], ["d"], []])
        XCTAssertTrue(layout.cut)
    }

    func testAStepInsideAParagraphIsDrawnAtTheBreakBeforeIt() {
        let text = "One.\n\nTwo is long."
        let layout = ReplyLayout.of(text, steps: [step("a", at: "One.\n\nTwo".count)])
        XCTAssertEqual(layout.parts, [.init(text: "One.", steps: [step("a", at: "One.\n\nTwo".count)]),
                                      .init(text: "Two is long.", steps: [])])
        XCTAssertEqual(ReplyLayout.of(text, steps: [step("b", at: 2)]).lead.map(\.id), ["b"],
                       "a step before the first break is drawn under the person's turn")
    }

    func testABreakInsideACodeFenceIsNoCut() {
        let text = "Here:\n\n```\nline one\n\nline two\n```\n\nThat's it."
        let inFence = "Here:\n\n```\nline one".count
        let layout = ReplyLayout.of(text, steps: [step("a", at: inFence)])
        XCTAssertEqual(layout.parts.map(\.text), ["Here:", "```\nline one\n\nline two\n```\n\nThat's it."])
        XCTAssertEqual(layout.parts.first?.steps.map(\.id), ["a"])
        let after = "Here:\n\n```\nline one\n\nline two\n```".count
        XCTAssertEqual(ReplyLayout.of(text, steps: [step("b", at: after)]).parts.map(\.text),
                       ["Here:\n\n```\nline one\n\nline two\n```", "That's it."], "the break after the fence is a cut")
    }

    func testAStepAtOrPastTheEndOfTheWordsIsDrawnAfterThem() {
        let text = "Working on it."
        let layout = ReplyLayout.of(text, steps: [step("a", at: text.count), step("b", at: text.count + 40)])
        XCTAssertEqual(layout.parts, [.init(text: text, steps: [step("a", at: text.count), step("b", at: text.count + 40)])])
        XCTAssertEqual(ReplyLayout.of("", steps: [step("c", at: 3)]).lead.map(\.id), ["c"],
                       "with no words yet, every step stands under the person's turn")
    }

    /// Which reply a person's steps are laid out with: a reply of the log by its parents, and the
    /// reply still drawn as it was written once its turn has ended (`writingWork`, with no live
    /// turn) by the turn it answers, so its steps do not leave its words until the log has it.
    @MainActor
    func testTheTranscriptLaysOutTheLogsReplyAndTheWrittenOneWithTheirPersonsSteps() {
        let person = Turn(ref: TurnRef(device: DeviceID("phone"), sequence: 1), parents: [], role: .person,
                          text: "Why?", at: Date(), nonce: "n1")
        let text = "One.\n\nTwo."
        let steps = [step("a", at: 0), step("b", at: "One.".count)]
        let logged = Turn(ref: TurnRef(device: DeviceID("hub"), sequence: 2), parents: [person.ref], role: .assistant,
                          text: text, at: Date(), nonce: "r1")
        let fromLog = TranscriptView(turns: [person, logged], work: ["n1": steps]).laid
        XCTAssertEqual(fromLog.nonces[logged.ref], "n1")
        XCTAssertEqual(fromLog.layouts["n1"]?.lead.map(\.id), ["a"])
        XCTAssertEqual(fromLog.layouts["n1"]?.parts.first?.steps.map(\.id), ["b"])

        let writing = Turn(ref: TurnRef(device: DeviceID("writing"), sequence: 0), parents: [], role: .assistant,
                           text: text, at: Date(), nonce: TranscriptView.writingNonce)
        let ended = TranscriptView(turns: [person], writing: writing, work: ["n1": steps], liveWork: nil, writingWork: "n1").laid
        XCTAssertEqual(ended.nonces[writing.ref], "n1")
        XCTAssertEqual(ended.layouts["n1"]?.cut, true)
        XCTAssertNil(TranscriptView(turns: [person], writing: writing, work: ["n1": steps]).laid.layouts["n1"],
                     "with no turn named, the written reply is drawn whole")
    }

    func testTwoStepsInOneRunOfNewlinesAreCutOnceWhereItBegins() {
        let text = "Para1\n\n\nPara2"
        let layout = ReplyLayout.of(text, steps: [step("a", at: 5), step("b", at: 6), step("c", at: 13)])
        XCTAssertEqual(layout.parts.map(\.text), ["Para1", "Para2"])
        XCTAssertEqual(layout.parts.map { $0.steps.map(\.id) }, [["a", "b"], ["c"]])
        XCTAssertEqual(ReplyLayout.breaks(text, Array(text)).map(\.cut), [5])
    }

    /// Four spaces before backticks make code, not a fence: the reply is not taken for one fence
    /// from there to its end.
    func testIndentedBackticksAreCodeAndOpenNoFence() {
        let text = "Intro.\n\n    ```\n\nAfter.\n\nMore."
        let layout = ReplyLayout.of(text, steps: [step("a", at: "Intro.\n\n    ```\n\nAfter.".count)])
        XCTAssertEqual(layout.parts.map(\.text), ["Intro.\n\n    ```\n\nAfter.", "More."])
        XCTAssertEqual(layout.parts.map { $0.steps.map(\.id) }, [["a"], []])
    }

    func testABlankLineOfSpacesIsABreak() {
        let layout = ReplyLayout.of("One.\n \nTwo.\n\nThree.", steps: [step("a", at: "One.".count)])
        XCTAssertEqual(layout.parts.map(\.text), ["One.", "Two.\n\nThree."])
        XCTAssertEqual(layout.parts.first?.steps.map(\.id), ["a"])
    }

    /// An indented code block with a blank line in it is one block, numbered once.
    func testAnIndentedCodeBlockIsNotCut() {
        let text = "    alpha\n\n    beta\n\nDone."
        let layout = ReplyLayout.of(text, steps: [step("a", at: "    alpha".count)])
        XCTAssertEqual(layout.lead.map(\.id), ["a"])
        XCTAssertEqual(layout.parts, [.init(text: text, steps: [])])
    }

    /// A carriage return alone ends a line, as it does for the parse.
    func testACarriageReturnEndsALine() {
        let layout = ReplyLayout.of("One.\r\rTwo.", steps: [step("a", at: "One.".count)])
        XCTAssertEqual(layout.parts.map(\.text), ["One.", "Two."])
        XCTAssertEqual(layout.parts.first?.steps.map(\.id), ["a"])
        let mixed = ReplyLayout.of("One.\r\n\r\nTwo.\r\rThree.", steps: [step("b", at: "One.\r\n\r\nTwo.".count)])
        XCTAssertEqual(mixed.parts.map(\.text), ["One.\n\nTwo.", "Three."])
    }

    /// A quote is one block: a step after its first paragraph is drawn before it.
    func testAQuoteIsNotCut() {
        let text = "Intro.\n\n> First.\n>\n> Second.\n\nEnd."
        let layout = ReplyLayout.of(text, steps: [step("a", at: "Intro.\n\n> First.".count)])
        XCTAssertEqual(layout.parts.map(\.text), ["Intro.", "> First.\n>\n> Second.\n\nEnd."])
        XCTAssertEqual(layout.parts.first?.steps.map(\.id), ["a"])
    }

    /// A list is one block: a step between its items is drawn before it, so its numbers stand.
    func testAListIsNotCut() {
        let text = "Steps:\n\n1. a\n\n2. b\n\nEnd."
        let layout = ReplyLayout.of(text, steps: [step("a", at: "Steps:\n\n1. a".count)])
        XCTAssertEqual(layout.parts.map(\.text), ["Steps:", "1. a\n\n2. b\n\nEnd."])
    }
}
