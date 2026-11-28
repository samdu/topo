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
        let big = turn(100)
        cast.begin([big])
        cast.keep(.call(id: "huge", input: String(repeating: "a", count: ReplyCast.budget + 1)))
        #expect(cast.step(HubMind.mark(of: big.nonce), "huge") != nil, "the reply being written is kept over the budget")
        #expect(cast.step(HubMind.mark(of: turns.last!.nonce), "c") == nil, "older replies go to make room")
    }
}
