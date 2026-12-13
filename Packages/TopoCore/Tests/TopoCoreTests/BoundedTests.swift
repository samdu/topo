import Foundation
import os
import Testing
@testable import TopoCore

/// `Bounded.within` answers with `work`'s answer inside the bound, nil at it, and nil at once when
/// its caller is cancelled; whichever loses is cancelled.
@Suite struct BoundedTests {
    @Test func anAnswerInsideTheBoundIsTheAnswer() async {
        let answer = await Bounded.within(.seconds(5)) { 7 }
        #expect(answer == 7)
    }

    @Test func theBoundAnswersNilAndCancelsTheWork() async {
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let answer: Int? = await Bounded.within(.milliseconds(100)) {
            try? await Task.sleep(for: .seconds(30))
            cancelled.withLock { $0 = Task.isCancelled }
            return 1
        }
        #expect(answer == nil)
        #expect(await eventually { cancelled.withLock { $0 } })
    }

    /// The caller's cancel is nil at once, long before the bound, and reaches `work`.
    @Test func aCancelledCallerGetsNilAtOnceAndTheWorkIsCancelled() async {
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let began = ContinuousClock.now
        let call = Task { () -> Int? in
            await Bounded.within(.seconds(30)) {
                try? await Task.sleep(for: .seconds(30))
                cancelled.withLock { $0 = Task.isCancelled }
                return 1
            }
        }
        try? await Task.sleep(for: .milliseconds(100))
        call.cancel()
        let answer = await call.value
        #expect(answer == nil)
        #expect(ContinuousClock.now - began < .seconds(10))
        #expect(await eventually { cancelled.withLock { $0 } })
    }

    /// A caller cancelled before it calls: nil at once.
    @Test func aCallerCancelledBeforeTheCallGetsNil() async {
        let began = ContinuousClock.now
        let call = Task { () -> Int? in
            while !Task.isCancelled { await Task.yield() }
            return await Bounded.within(.seconds(30)) {
                try? await Task.sleep(for: .seconds(30))
                return 1
            }
        }
        call.cancel()
        let answer = await call.value
        #expect(answer == nil)
        #expect(ContinuousClock.now - began < .seconds(10))
    }

    /// A cancel whose thread has set the task's flag and not yet run its handler, landing while the
    /// tasks are made: nil at once, never the work's answer to its own cancel. The flag is answered
    /// for (unset at the first read, set at the second) and no cancel is sent, so the handler never
    /// runs and only the second read answers at once. Repeated, because without that answer the
    /// cancelled bound's nil can still beat the work's 1; it stops at the first wrong one.
    @Test func aCancelWhoseHandlerHasNotRunIsStillNil() async {
        for _ in 0..<200 {
            let cancelled = OSAllocatedUnfairLock(initialState: false)
            let began = ContinuousClock.now
            var reads = 0
            let answer: Int? = await Bounded.within(.seconds(30), isCancelled: {
                reads += 1
                return reads > 1
            }) {
                try? await Task.sleep(for: .seconds(30))
                cancelled.withLock { $0 = Task.isCancelled }
                return 1
            }
            let prompt = ContinuousClock.now - began < .seconds(10)
            let told = await eventually { cancelled.withLock { $0 } }
            #expect(answer == nil)
            #expect(reads == 2)
            #expect(prompt)
            #expect(told)
            guard answer == nil, reads == 2, prompt, told else { return }
        }
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
        return condition()
    }
}
