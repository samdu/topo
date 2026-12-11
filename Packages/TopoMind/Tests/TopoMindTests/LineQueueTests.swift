import Foundation
import Testing
@testable import TopoMind

/// The silence bound of the mind's stdout (`LineQueue.next(within:)`) against a host that stalls
/// the hub: what the process wrote inside the bound and this one has not read yet is not silence.
@Suite struct LineQueueTests {
    /// A word a test sets and clears from any thread.
    final class Switch: @unchecked Sendable {
        private let lock = NSLock()
        private var on: Bool
        init(_ on: Bool) { self.on = on }
        var isOn: Bool { lock.withLock { on } }
        func set(_ value: Bool) { lock.withLock { on = value } }
    }

    /// Mutant: the bound judged on the timer alone, so a line in the pipe as a stalled hub wakes
    /// is silence whenever the timer runs before the reading thread.
    @Test func aBoundThatRunsOutWithBytesInThePipeWaitsForTheirLine() async throws {
        let unread = Switch(true)
        let queue = LineQueue(unread: { unread.isOn })
        let next = Task { await queue.next(within: .milliseconds(50)) }
        // Past the bound many times over, with the bytes still waiting.
        try await Task.sleep(for: .milliseconds(400))
        queue.push("written within the bound")
        unread.set(false)
        #expect(await next.value == .line("written within the bound"))
    }

    /// Bytes that are taken and make no line leave the bound to run out as before.
    @Test func bytesTakenWithNoLineAreSilenceStill() async throws {
        let unread = Switch(true)
        let queue = LineQueue(unread: { unread.isOn })
        let next = Task { await queue.next(within: .milliseconds(50)) }
        try await Task.sleep(for: .milliseconds(200))
        unread.set(false)
        #expect(await next.value == .timedOut)
    }

    @Test func nothingInThePipeIsSilenceAtTheBound() async {
        let queue = LineQueue()
        #expect(await queue.next(within: .milliseconds(50)) == .timedOut)
    }
}
