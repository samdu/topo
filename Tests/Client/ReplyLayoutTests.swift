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
}
