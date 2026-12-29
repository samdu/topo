import Foundation
import os
import Testing
@testable import TopoMind

@Suite struct HubTermTests {
    private final class Seen: Sendable {
        let endings = OSAllocatedUnfairLock<[HubTerm.Ending]>(initialState: [])
        let quits = OSAllocatedUnfairLock(initialState: 0)
        let bounds = OSAllocatedUnfairLock<[(Duration, @Sendable () -> Void)]>(initialState: [])
        func term() -> HubTerm {
            HubTerm(after: { [self] bound, block in bounds.withLock { $0.append((bound, block)) } },
                    end: { [self] ending in endings.withLock { $0.append(ending) } })
        }
    }

    @Test func aSignalBeforeTheStartIsTheExit() {
        let seen = Seen(), term = seen.term()
        term.signalled()
        #expect(seen.endings.withLock { $0 } == [.beforeStart])
        #expect(seen.bounds.withLock { $0.isEmpty })
    }

    @Test func aSignalAfterTheStartRunsTheHubsQuitAndExitsNothingItself() {
        let seen = Seen(), term = seen.term()
        term.started { seen.quits.withLock { $0 += 1 } }
        term.signalled()
        #expect(seen.quits.withLock { $0 } == 1)
        #expect(seen.endings.withLock { $0.isEmpty })
        #expect(seen.bounds.withLock { $0.map(\.0) } == [.seconds(10)])
    }

    @Test func aQuitNotDoneByItsBoundIsEndedThere() throws {
        let seen = Seen(), term = seen.term()
        term.started {}
        term.signalled()
        let bound = try #require(seen.bounds.withLock { $0.first })
        bound.1()
        #expect(seen.endings.withLock { $0 } == [.unfinished])
    }

    /// The signal source is one for the process's life, so a signal on either side of the start
    /// is heard: the one before it exits, and the one after it quits.
    @Test func theSameListenerHearsASignalOnEitherSideOfTheStart() {
        let seen = Seen(), term = seen.term()
        term.signalled()
        term.started { seen.quits.withLock { $0 += 1 } }
        term.signalled()
        #expect(seen.endings.withLock { $0 } == [.beforeStart])
        #expect(seen.quits.withLock { $0 } == 1)
    }
}
