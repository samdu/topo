import Darwin
import Foundation
import Testing
@testable import TopoMind

/// The silence bound of the mind's stdout (`LineQueue.next(within:)`) against a host that stalls
/// the hub: what the process wrote by the bound and this one has not made lines of yet is not
/// silence, and what it writes after is.
@Suite(.timeLimit(.minutes(1))) struct LineQueueTests {
    /// A backlog the test moves: a mark that `behind` names, and how far the thread has pushed.
    final class Behind: @unchecked Sendable {
        private let lock = NSLock()
        private var mark: UInt64?
        private var pushed: UInt64 = 0
        private var looks = 0
        var asked: Int { lock.withLock { looks } }
        init(_ mark: UInt64?) { self.mark = mark }
        func push(to value: UInt64) { lock.withLock { pushed = value } }
        var backlog: LineQueue.Backlog {
            LineQueue.Backlog(behind: { [self] in lock.withLock { looks += 1; return mark } },
                              reached: { [self] mark in lock.withLock { pushed >= mark } })
        }
    }

    /// Mutant: the bound judged on the timer alone, so a line in the pipe as a stalled hub wakes
    /// is silence whenever the timer runs before the reading thread.
    @Test func aBoundThatRunsOutWithBytesBehindWaitsForTheirLine() async throws {
        let behind = Behind(10)
        let queue = LineQueue(backlog: behind.backlog)
        let next = Task { await queue.next(within: .milliseconds(50)) }
        // The bound has run out and found the bytes behind (and is looking again) before the line
        // is pushed: a bound on the timer alone has answered by then.
        #expect(await eventually(10) { behind.asked >= 1 })
        try await Task.sleep(for: .milliseconds(100))
        queue.push("written within the bound")
        behind.push(to: 10)
        #expect(await next.value == .line("written within the bound"))
    }

    /// Bytes reached that made no line leave the bound to run out, and the mark is the one taken
    /// as it ran out: asked once, so what is written after it is not waited for.
    @Test func bytesReachedWithNoLineAreSilenceStill() async throws {
        let behind = Behind(10)
        let queue = LineQueue(backlog: behind.backlog)
        let next = Task { await queue.next(within: .milliseconds(50)) }
        try await Task.sleep(for: .milliseconds(200))
        behind.push(to: 10)
        #expect(await next.value == .timedOut)
        #expect(behind.asked == 1)
    }

    @Test func nothingBehindIsSilenceAtTheBound() async {
        let queue = LineQueue()
        #expect(await queue.next(within: .milliseconds(50)) == .timedOut)
    }

    /// Mutant: a bound that waits while any bytes are in the pipe, which a process writing with no
    /// newline keeps full: neither the silence bound nor the turn's would ever run out.
    @Test func aProcessThatWritesWithNoLineIsSilentAtTheBound() async throws {
        let process = try MindProcess(executable: "/bin/sh", arguments: ["-c", "while :; do printf '%4096s' x; done"],
                                      environment: [:], directory: NSTemporaryDirectory())
        let began = ContinuousClock.now
        #expect(await process.stdout.next(within: .milliseconds(200)) == .timedOut)
        #expect(ContinuousClock.now - began < .seconds(30))
        _ = await process.terminate(grace: .seconds(1))
    }

    /// Bytes the reading thread has read and not yet pushed as lines are behind, though the pipe
    /// holds none of them: mutant, a read not counted, which is the silence race again.
    @Test func bytesReadAndNotPushedAreBehindUntilCaughtUp() throws {
        var fds: [Int32] = [-1, -1]
        try #require(pipe(&fds) == 0)
        defer { close(fds[1]) }
        let end = PipeEnd(fds[0])
        defer { end.close() }
        let bytes = Array("a line\n".utf8)
        try #require(write(fds[1], bytes, bytes.count) == bytes.count)
        var buffer = [UInt8](repeating: 0, count: 64)
        let (count, _) = buffer.withUnsafeMutableBytes { end.read(into: $0) }
        #expect(count == bytes.count)
        let mark = try #require(end.behind())
        #expect(mark == UInt64(bytes.count))
        #expect(!end.reached(mark))
        end.caughtUp()
        #expect(end.reached(mark))
        #expect(end.behind() == nil)
    }

    /// What `PipeEnd` asks the pipe (`FIONREAD`, by its number): bytes written and not read are
    /// behind, and none once the end is closed.
    @Test func thePipeSaysWhatIsWaitingInIt() throws {
        var fds: [Int32] = [-1, -1]
        try #require(pipe(&fds) == 0)
        defer { close(fds[1]) }
        let end = PipeEnd(fds[0])
        #expect(end.behind() == nil)
        let bytes = Array("abc".utf8)
        try #require(write(fds[1], bytes, bytes.count) == 3)
        #expect(end.behind() == 3)
        #expect(!end.reached(3))
        end.close()
        #expect(end.behind() == nil)
        #expect(end.reached(3))
    }
}
