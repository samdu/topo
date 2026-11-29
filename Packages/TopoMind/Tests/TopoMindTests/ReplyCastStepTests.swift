import Foundation
import Testing
import TopoCore
@testable import TopoMind

/// The calls of a reply in full, as the cast keeps them for a phone that asks: under the marks of
/// the reply they were made in, past its end, within the count and the budget, and none once
/// the mind stops.
@Suite struct ReplyCastStepTests {
    private func turn(_ n: Int64) -> Turn {
        Turn(ref: TurnRef(device: DeviceID("ios-1"), sequence: n), parents: [], role: .person, text: "t", at: Date())
    }

    @Test func aCallIsKeptUnderItsRepliesMarksPastTheEnd() {
        let cast = ReplyCast(), one = turn(1), other = turn(2)
        let mark = HubMind.mark(of: one.nonce)
        cast.keep(.call(id: "early", input: "x"))
        cast.begin([one])
        cast.keep(.call(id: "toolu_a", input: "command: ls"))
        cast.keep(.result(id: "toolu_a", ok: false, text: "no such file"))
        cast.keep(.result(id: "toolu_never", ok: true, text: "y"))
        cast.end()
        cast.keep(.call(id: "late", input: "z"))
        #expect(cast.step(mark, "toolu_a") == StepContent(input: "command: ls", output: "no such file", ok: false))
        #expect(cast.step(mark.uppercased(), "toolu_a") != nil, "a mark is read whatever its case")
        #expect(cast.step(HubMind.mark(of: other.nonce), "toolu_a") == nil, "another turn's mark")
        for id in ["early", "toolu_never", "late"] { #expect(cast.step(mark, id) == nil, "\(id) was kept") }
        cast.forget()
        #expect(cast.step(mark, "toolu_a") == nil, "a stop keeps nothing")
    }

    @Test func aThoughtIsKeptAsADoneStepOfItsTextAndGoesAtAStop() {
        let cast = ReplyCast(), one = turn(1)
        let mark = HubMind.mark(of: one.nonce)
        cast.keep(.thought(id: "thought-1", text: "before any reply"))
        cast.begin([one])
        cast.keep(.thought(id: "thought-1", text: "weigh it"))
        cast.end()
        #expect(cast.step(mark, "thought-1") == StepContent(input: "weigh it", output: "", ok: true))
        #expect(cast.step(mark, "thought-2") == nil)
        cast.begin([turn(2)])
        cast.keep(.thought(id: "big", text: String(repeating: "t", count: ReplyCast.budget + 1)))
        #expect(cast.step(HubMind.mark(of: turn(2).nonce), "big") == nil, "a thought past the budget is not kept")
        cast.end()
        cast.forget()
        #expect(cast.step(mark, "thought-1") == nil, "a stop keeps no thought")
    }

    @Test func theOldestRepliesGoPastTheCountAndTheBudgetButNeverTheOneBeingWritten() {
        let cast = ReplyCast()
        let turns = (1...Int64(ReplyCast.keepReplies + 1)).map(turn)
        for t in turns {
            cast.begin([t])
            cast.keep(.call(id: "c", input: "i"))
            cast.end()
        }
        #expect(cast.step(HubMind.mark(of: turns[0].nonce), "c") == nil, "the oldest past the count")
        #expect(cast.step(HubMind.mark(of: turns[1].nonce), "c") != nil)
        let big = turn(100), mark = HubMind.mark(of: big.nonce)
        cast.begin([big])
        cast.keep(.call(id: "large", input: String(repeating: "a", count: ReplyCast.budget - 10)))
        #expect(cast.step(mark, "large") != nil, "the reply being written is kept, up to the budget")
        #expect(cast.step(HubMind.mark(of: turns[1].nonce), "c") == nil, "older replies go to make room, the oldest first")
        cast.keep(.call(id: "more", input: String(repeating: "b", count: 11)))
        #expect(cast.step(mark, "more") == nil, "a call past the budget is not kept")
        cast.keep(.call(id: "small", input: "i"))
        cast.keep(.result(id: "small", ok: true, text: String(repeating: "c", count: 20)))
        #expect(cast.step(mark, "small") == nil, "nor one whose result takes it past")
        cast.keep(.call(id: "tiny", input: "j"))
        #expect(cast.step(mark, "tiny") == StepContent(input: "j", output: "", ok: nil), "a call with no result has no outcome")
    }
}
