import Foundation
import Testing
@testable import TopoMind

@Suite struct HubInstanceTests {
    private func scratch() -> URL {
        HubInstance.lock(in: FileManager.default.temporaryDirectory.appending(path: "hub-instance-\(UUID().uuidString)"))
    }

    private func held(_ taking: HubLock.Taking) -> HubLock? {
        if case .held(let lock) = taking { return lock }
        return nil
    }

    @Test func onlyLaunchdsJobUnderTheAgentsLabelIsKept() {
        #expect(HubInstance.isKept(environment: ["XPC_SERVICE_NAME": HubInstance.agentLabel]))
        #expect(!HubInstance.isKept(environment: ["XPC_SERVICE_NAME": "application.zone.hexagon.topo.hub.1234.5678"]))
        #expect(!HubInstance.isKept(environment: ["XPC_SERVICE_NAME": "zone.hexagon.topo-spike.hub"]))
        #expect(!HubInstance.isKept(environment: [:]))
    }

    @Test func theAgentsPropertyListIsNamedForItsLabel() {
        #expect(HubInstance.agentPlist == HubInstance.agentLabel + ".plist")
    }

    @Test func theFirstTakeHoldsTheLockAndASecondIsToldWhoHasIt() throws {
        let url = scratch()
        let first = try #require(held(try HubLock.take(at: url, pid: 4242)))
        guard case .taken(let holder) = try HubLock.take(at: url, pid: 77) else {
            Issue.record("a second take held a lock already held"); return
        }
        #expect(holder == 4242)
        first.release()
    }

    @Test func aLockLetGoIsTakenByTheNextAndNamesIt() throws {
        let url = scratch()
        try #require(held(try HubLock.take(at: url, pid: 4242))).release()
        let second = try #require(held(try HubLock.take(at: url, pid: 77)))
        guard case .taken(let holder) = try HubLock.take(at: url, pid: 5) else {
            Issue.record("a third take held a lock already held"); return
        }
        #expect(holder == 77)
        second.release()
    }

    @Test func aPidLeftInAFileNobodyLocksKeepsNobodyOut() throws {
        let url = scratch()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("99999\n".utf8).write(to: url)
        #expect(held(try HubLock.take(at: url)) != nil)
    }

    @Test func aHubAloneRunsHoweverItWasStarted() throws {
        for kept in [false, true] {
            guard case .run(let lock) = try HubInstance.settle(at: scratch(), kept: kept, quit: { _ in Issue.record("asked a hub to quit") }) else {
                Issue.record("a hub alone did not run"); return
            }
            lock.release()
        }
    }

    @Test func aHubOpenedBesideAnotherYieldsAndAsksNothingOfIt() throws {
        let url = scratch()
        let running = try #require(held(try HubLock.take(at: url, pid: 4242)))
        guard case .yield(let holder) = try HubInstance.settle(at: url, kept: false, quit: { _ in Issue.record("asked the running hub to quit") },
                                                               sleep: { _ in Issue.record("waited") }) else {
            Issue.record("a hub beside another did not yield"); return
        }
        #expect(holder == 4242)
        // The running hub's lock is untouched by the one that yielded.
        guard case .taken = try HubLock.take(at: url) else { Issue.record("the yield took the lock"); return }
        running.release()
    }

    @Test func theKeptHubAsksTheHolderOnceAndRunsWhenTheLockIsLetGo() throws {
        let url = scratch()
        let running = try #require(held(try HubLock.take(at: url, pid: 4242)))
        var asked: [pid_t] = [], pauses = 0
        let settled = try HubInstance.settle(at: url, kept: true, quit: { asked.append($0) },
                                             sleep: { _ in pauses += 1; if pauses == 3 { running.release() } })
        guard case .run(let lock) = settled else { Issue.record("the kept hub did not run once the holder had gone"); return }
        #expect(asked == [4242])
        #expect(pauses == 3)
        guard case .taken(let holder) = try HubLock.take(at: url) else { Issue.record("the kept hub does not hold the lock"); return }
        #expect(holder == getpid())
        lock.release()
    }

    @Test func theKeptHubGivesUpAtItsPatienceWithTheHolderStillRunning() throws {
        let url = scratch()
        let running = try #require(held(try HubLock.take(at: url, pid: 4242)))
        var slept: Duration = .zero
        let settled = try HubInstance.settle(at: url, kept: true, quit: { _ in },
                                             patience: .seconds(15), pause: .seconds(1), sleep: { slept += $0 })
        guard case .blocked(let holder) = settled else { Issue.record("the kept hub ran beside a hub that had not gone"); return }
        #expect(holder == 4242)
        #expect(slept == .seconds(15))
        running.release()
    }

    @Test func aLockThatCannotBeOpenedThrows() {
        #expect(throws: (any Error).self) { try HubLock.take(at: URL(fileURLWithPath: "/dev/null/hub.lock")) }
    }
}
