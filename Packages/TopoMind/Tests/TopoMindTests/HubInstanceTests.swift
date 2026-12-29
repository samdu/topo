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
        let start = ContinuousClock.now
        var slept: Duration = .zero
        let settled = try HubInstance.settle(at: url, kept: true, quit: { _ in },
                                             patience: .seconds(15), pause: .seconds(1),
                                             now: { start + slept }, sleep: { slept += $0 })
        guard case .blocked(let holder) = settled else { Issue.record("the kept hub ran beside a hub that had not gone"); return }
        #expect(holder == 4242)
        #expect(slept == .seconds(15))
        running.release()
    }

    /// The patience is time on the clock: a pause that took far longer than it asked for (the
    /// process suspended) is the whole of the wait, not one of a count of pauses.
    @Test func aPauseThatOutlastsThePatienceIsTheLastOne() throws {
        let url = scratch()
        let running = try #require(held(try HubLock.take(at: url, pid: 4242)))
        let start = ContinuousClock.now
        var passed: Duration = .zero, pauses = 0
        let settled = try HubInstance.settle(at: url, kept: true, quit: { _ in },
                                             patience: .seconds(15), pause: .milliseconds(100),
                                             now: { start + passed }, sleep: { _ in pauses += 1; passed += .seconds(20) })
        guard case .blocked = settled else { Issue.record("the kept hub ran beside a hub that had not gone"); return }
        #expect(pauses == 1)
        running.release()
    }

    @Test func theExecutableIsAskedToKeepOnlyByItsOwnFlag() {
        #expect(HubInstance.Ask.read(arguments: ["TopoHub"]) == nil)
        #expect(HubInstance.Ask.read(arguments: ["TopoHub", "-NSDocumentRevisionsDebugMode", "YES"]) == nil)
        #expect(HubInstance.Ask.read(arguments: ["TopoHub", "--keep", "on"]) == .keep(true))
        #expect(HubInstance.Ask.read(arguments: ["TopoHub", "--keep", "off"]) == .keep(false))
        #expect(HubInstance.Ask.read(arguments: ["TopoHub", "--keep", "status"]) == .status)
        #expect(HubInstance.Ask.read(arguments: ["TopoHub", "--keep"]) == .unknown(""))
        #expect(HubInstance.Ask.read(arguments: ["TopoHub", "--keep", "yes"]) == .unknown("yes"))
    }

    @Test func onlyAHubOnTheRealStoreRegistersTheAgent() {
        #expect(HubInstance.registers(memory: false))
        #expect(!HubInstance.registers(memory: true))
    }

    /// The agent's property list as it is committed: the keys launchd keeps the hub by.
    @Test func theCommittedAgentIsTheHubKeptAfterACrashAndNotAfterAQuit() throws {
        let plist = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appending(path: "../../../../Apps/TopoHubAgent/\(HubInstance.agentPlist)").standardizedFileURL
        let read = try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil)
        let agent = try #require(read as? [String: Any])
        #expect(agent["Label"] as? String == HubInstance.agentLabel)
        #expect(agent["BundleProgram"] as? String == "Contents/MacOS/TopoHub")
        #expect(agent["RunAtLoad"] as? Bool == true)
        #expect(agent["KeepAlive"] as? [String: Bool] == ["SuccessfulExit": false])
        #expect(agent["ThrottleInterval"] as? Int == 60)
        #expect(agent["LimitLoadToSessionType"] as? String == "Aqua")
        #expect(agent["ProcessType"] as? String == "Interactive")
        #expect(Set(agent.keys) == ["Label", "BundleProgram", "RunAtLoad", "KeepAlive", "ThrottleInterval", "LimitLoadToSessionType", "ProcessType"])
    }

    /// Another process's lock keeps this one out, and is let go when that process is killed.
    @Test func anotherProcesssLockKeepsThisOneOutUntilThatProcessDies() throws {
        let url = scratch()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let holder = Process(), out = Pipe()
        holder.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        holder.arguments = ["-c", "import fcntl,os,sys,time\nf=open(sys.argv[1],'a+')\nfcntl.flock(f,fcntl.LOCK_EX)\nf.truncate(0);f.write(str(os.getpid()));f.flush()\nprint('held',flush=True)\ntime.sleep(600)", url.path]
        holder.standardOutput = out
        try holder.run()
        defer { if holder.isRunning { kill(holder.processIdentifier, SIGKILL) } }
        #expect(String(decoding: out.fileHandleForReading.availableData, as: UTF8.self).hasPrefix("held"))
        guard case .taken(let named) = try HubLock.take(at: url) else { Issue.record("took a lock another process holds"); return }
        #expect(named == holder.processIdentifier)
        kill(holder.processIdentifier, SIGKILL)
        holder.waitUntilExit()
        guard case .held(let lock) = try HubLock.take(at: url) else { Issue.record("a killed process's lock still stands"); return }
        lock.release()
    }

    @Test func aLockThatCannotBeOpenedThrows() {
        #expect(throws: (any Error).self) { try HubLock.take(at: URL(fileURLWithPath: "/dev/null/hub.lock")) }
    }

    /// The hub the updater opened hands back to launchd only when a kept hub left the mark, this
    /// launch is not the kept one, and the agent is registered.
    @Test func onlyAnUpdatedKeptHubsRelaunchHandsBack() {
        #expect(HubInstance.handsBack(marked: true, kept: false, registered: true))
        #expect(!HubInstance.handsBack(marked: false, kept: false, registered: true))
        #expect(!HubInstance.handsBack(marked: true, kept: true, registered: true))
        #expect(!HubInstance.handsBack(marked: true, kept: false, registered: false))
    }

    /// A hub asks a feed only when it was built with one, and on the in-memory store only when
    /// a trial says so: a development build has none, so no release replaces it.
    @Test func onlyABuildWithAFeedAsksIt() {
        let feed = "https://topo.hexagon.zone/hub/appcast.xml"
        let real = HubLaunch(environment: [:], entitled: true)
        #expect(real.updates(feed: feed))
        #expect(!real.updates(feed: nil))
        #expect(!real.updates(feed: ""))
        // The trial's variable is nothing on the real store.
        #expect(!HubLaunch(environment: ["TOPO_HUB_UPDATES": "1"], entitled: true).updates(feed: ""))
        #expect(!HubLaunch(environment: ["TOPO_STORE": "memory"], entitled: true).updates(feed: feed))
        #expect(!HubLaunch(environment: [:], entitled: false).updates(feed: feed))
        #expect(HubLaunch(environment: ["TOPO_STORE": "memory", "TOPO_HUB_UPDATES": "1"], entitled: true).updates(feed: feed))
        #expect(!HubLaunch(environment: ["TOPO_STORE": "memory", "TOPO_HUB_UPDATES": "1"], entitled: true).updates(feed: nil))
    }
}
