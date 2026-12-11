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

    /// A caller cancelled before it calls: nil, and the work told so.
    @Test func aCallerCancelledBeforeTheCallGetsNil() async {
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
    }

    /// A cancel sent from a thread that may be preempted between setting the task's flag and
    /// running its handler: still nil, never the work's answer to its own cancel.
    @Test(.timeLimit(.minutes(1))) func aCancelFromAPreemptedThreadIsStillNil() async {
        let stop = OSAllocatedUnfairLock(initialState: false)
        let burners = (0..<ProcessInfo.processInfo.activeProcessorCount).map { _ in
            Thread { while !stop.withLock({ $0 }) { _ = (0..<200).reduce(0, &+) } }
        }
        burners.forEach { $0.qualityOfService = .userInitiated; $0.start() }
        defer { stop.withLock { $0 = true } }
        var values = 0
        for i in 0..<5000 {
            let call = Task.detached(priority: .high) { () -> Int? in
                await Bounded.within(.seconds(60)) {
                    try? await Task.sleep(for: .seconds(60))
                    return 1
                }
            }
            for _ in 0..<(i % 4) { await Task.yield() }
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                DispatchQueue.global(qos: .background).async { call.cancel(); done.resume() }
            }
            if await call.value != nil { values += 1 }
        }
        #expect(values == 0)
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
        return condition()
    }
}
