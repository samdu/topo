import Foundation
import os
import Testing
import TopoCore
@testable import TopoMind

/// The fetch against an installer of the suite's own: no test here reaches the network or the
/// person's home.
@Suite struct ClaudeFetchTests {
    private let home = FileManager.default.temporaryDirectory.appending(path: "topo-fetch-\(UUID().uuidString)", directoryHint: .isDirectory)
    private var claude: URL { home.appending(path: ".local/bin/claude") }

    /// An installer that does what `body` says, with the home and the channel it was given.
    private func fetch(_ body: String, bound: Duration = .seconds(20), downloads: OSAllocatedUnfairLock<Int>? = nil) -> ClaudeFetch {
        ClaudeFetch(claude: claude, home: home, bound: bound, download: {
            downloads?.withLock { $0 += 1 }
            return Data("#!/bin/bash\n\(body)\n".utf8)
        })
    }

    private static let installs = #"mkdir -p "$HOME/.local/bin" && printf '#!/bin/sh\necho %s\n' "$1" > "$HOME/.local/bin/claude" && chmod +x "$HOME/.local/bin/claude""#

    @Test func aMacWithNoneIsGivenOneFromTheStableChannelInItsOwnHome() async throws {
        let fetch = fetch(Self.installs)
        #expect(fetch.isNeeded)
        try await fetch.run()
        #expect(!fetch.isNeeded)
        #expect(try String(contentsOf: claude, encoding: .utf8).contains("echo stable"))
    }

    @Test func aMacWithOneDownloadsAndRunsNothing() async throws {
        try FileManager.default.createDirectory(at: claude.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\necho mine\n".utf8).write(to: claude)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claude.path)
        let downloads = OSAllocatedUnfairLock(initialState: 0)
        try await fetch("rm -rf \"$HOME\"", downloads: downloads).run()
        #expect(downloads.withLock { $0 } == 0)
        #expect(try String(contentsOf: claude, encoding: .utf8).contains("echo mine"))
    }

    @Test func anInstallerThatFailsSaysItsCodeAndItsLastWord() async {
        await #expect(throws: ClaudeFetch.Failure.installer(3, "not available in your region")) {
            try await fetch("echo first >&2; echo 'not available in your region' >&2; exit 3").run()
        }
        #expect(fetch("").isNeeded)
    }

    @Test func anInstallerThatSaysDoneAndLeavesNoClaudeIsAFailure() async {
        await #expect(throws: ClaudeFetch.Failure.missing(claude.path)) { try await fetch("exit 0").run() }
    }

    @Test func anInstallerPastItsBoundIsEndedWithWhatItStarted() async throws {
        let mark = home.appending(path: "child.pid")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let began = ContinuousClock.now
        await #expect(throws: ClaudeFetch.Failure.unfinished(.milliseconds(500))) {
            try await fetch("sleep 300 & echo $! > '\(mark.path)'; wait", bound: .milliseconds(500)).run()
        }
        #expect(ContinuousClock.now - began < .seconds(10))
        let child = try #require(pid_t(try String(contentsOf: mark, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(await eventually(5) { kill(child, 0) != 0 })
    }

    @Test func aCancelledFetchEndsTheInstaller() async throws {
        let fetch = fetch("sleep 300")
        let began = ContinuousClock.now
        let task = Task { try await fetch.run() }
        try await Task.sleep(for: .milliseconds(300))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(ContinuousClock.now - began < .seconds(10))
    }

    /// What the hub's death does: the lifeline's write end closes, and the watcher ends the
    /// installer and what it started, so a hub started again finds none running.
    @Test func anInstallerWhoseHubDiesIsEndedByItsWatcher() async throws {
        let mark = home.appending(path: "child.pid")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        var fetch = fetch("sleep 300 & echo $! > '\(mark.path)'; wait")
        let seen = OSAllocatedUnfairLock<MindProcess?>(initialState: nil)
        fetch.started = { process in seen.withLock { $0 = process } }
        let running = fetch
        let task = Task { try await running.run() }
        #expect(await eventually(5) { FileManager.default.fileExists(atPath: mark.path) && seen.withLock { $0 != nil } })
        let process = try #require(seen.withLock { $0 })
        #expect(process.watcherPID != nil)
        process.cutLifeline()
        await #expect(throws: ClaudeFetch.Failure.self) { try await task.value }
        let child = try #require(pid_t(try String(contentsOf: mark, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(await eventually(5) { kill(child, 0) != 0 })
    }

    /// The shell gone and a child of its left: the fetch ends the child before it answers.
    @Test func whatAnInstallerLeavesRunningIsEndedWhenItsShellExits() async throws {
        let mark = home.appending(path: "child.pid")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        await #expect(throws: ClaudeFetch.Failure.self) {
            try await fetch("sleep 300 & echo $! > '\(mark.path)'; exit 1").run()
        }
        let child = try #require(pid_t(try String(contentsOf: mark, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(kill(child, 0) != 0)
    }

    @Test func theInstallerRunsInThePersonsHome() async throws {
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try await fetch("pwd -P > where; " + Self.installs).run()
        let said = try String(contentsOf: home.appending(path: "where"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(URL(fileURLWithPath: said).resolvingSymlinksInPath().path == home.resolvingSymlinksInPath().path)
    }

    /// The lock outlives the fetch's own hold of it while anything the installer started lives,
    /// as after a hub's death: a second fetch starts no installer beside it, and says so.
    @Test func aSecondFetchRunsNoInstallerWhileOneStartedEarlierLives() async throws {
        let mark = home.appending(path: "child.pid")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        // A child in a session of its own, which no teardown of the group reaches, as a hub's
        // death with its watcher not yet run leaves the whole installer.
        var first = fetch("/usr/bin/perl -e 'use POSIX; setsid(); open(F, \">\", \"\(mark.path).part\"); print F $$; close F; rename(\"\(mark.path).part\", \"\(mark.path)\"); exec \"/bin/sleep\", \"300\"' & while [ ! -s '\(mark.path)' ]; do sleep 0.05; done; exit 1")
        first.patience = .seconds(1)
        await #expect(throws: ClaudeFetch.Failure.self) { try await first.run() }
        let child = try #require(pid_t(try String(contentsOf: mark, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        defer { kill(child, SIGKILL) }
        let downloads = OSAllocatedUnfairLock(initialState: 0)
        var second = fetch(Self.installs, downloads: downloads)
        second.patience = .seconds(1)
        try #require(kill(child, 0) == 0)
        await #expect(throws: ClaudeFetch.Failure.another(.seconds(1))) { try await second.run() }
        #expect(downloads.withLock { $0 } == 0)
        #expect(second.isNeeded)
        // Once it has gone the lock is free, and the fetch runs.
        kill(child, SIGKILL)
        second.patience = .seconds(10)
        try await second.run()
        #expect(!second.isNeeded)
    }

    /// A fetch that waited for another's installer finds the `claude` it left and runs nothing.
    @Test func aFetchThatWaitedForAnotherRunsNothingWhenThatOneInstalled() async throws {
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let downloads = OSAllocatedUnfairLock(initialState: 0)
        // The second begins once the first's installer is running, so the first holds the lock.
        let (running, began) = AsyncStream<Void>.makeStream()
        var first = fetch("sleep 1; " + Self.installs, downloads: downloads)
        first.started = { _ in began.yield() }
        let second = fetch("exit 9", downloads: downloads)
        let holder = first
        async let one: Void = holder.run()
        for await _ in running { break }
        try await second.run()
        try await one
        #expect(downloads.withLock { $0 } == 1)
        #expect(!second.isNeeded)
    }

    @Test func theScriptIsAskedOfAndAnsweredByAnthropicsHostsOverHTTPSAlone() async {
        #expect(ClaudeFetch.allows(URL(string: "https://claude.ai/install.sh")))
        #expect(ClaudeFetch.allows(URL(string: "https://downloads.claude.ai/claude-code-releases/bootstrap.sh")))
        #expect(!ClaudeFetch.allows(URL(string: "http://claude.ai/install.sh")))
        #expect(!ClaudeFetch.allows(URL(string: "https://claude.ai.example.com/install.sh")))
        #expect(!ClaudeFetch.allows(URL(string: "https://example.com/install.sh")))
        #expect(!ClaudeFetch.allows(nil))
        await #expect(throws: ClaudeFetch.Failure.self) { _ = try await ClaudeFetch.downloaded(from: URL(string: "https://example.com/install.sh")!) }
    }

    /// Answers of the suite's own for Anthropic's addresses: no request leaves the process.
    final class Answers: URLProtocol, @unchecked Sendable {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}
        override func startLoading() {
            let url = request.url!
            func answer(_ status: Int, _ headers: [String: String] = [:], _ body: String = "") {
                let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
                if let to = headers["Location"].flatMap(URL.init(string:)) {
                    // A redirect the session follows stops this load; one it refuses is answered
                    // with the redirect itself, as the system's own loader answers it.
                    client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: to), redirectResponse: response)
                }
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data(body.utf8))
                client?.urlProtocolDidFinishLoading(self)
            }
            switch (url.host() ?? "", url.path) {
            case ("claude.ai", "/install.sh"): answer(302, ["Location": "https://downloads.claude.ai/bootstrap.sh"])
            case ("claude.ai", "/elsewhere.sh"): answer(302, ["Location": "https://example.com/hop.sh"])
            case ("example.com", _): answer(302, ["Location": "https://downloads.claude.ai/bootstrap.sh"])
            case ("downloads.claude.ai", "/bootstrap.sh"): answer(200, [:], "#!/bin/bash\n")
            default: answer(404)
            }
        }
    }

    private var answered: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Answers.self]
        return configuration
    }

    @Test func aRedirectToAnthropicsOtherHostIsFollowedAndOneThroughAnotherHostIsNot() async throws {
        let script = try await ClaudeFetch.downloaded(from: URL(string: "https://claude.ai/install.sh")!, configuration: answered)
        #expect(String(decoding: script, as: UTF8.self) == "#!/bin/bash\n")
        // The chain would end at Anthropic's host with the script: the hop elsewhere is what refuses it.
        await #expect(throws: ClaudeFetch.Failure.self) {
            _ = try await ClaudeFetch.downloaded(from: URL(string: "https://claude.ai/elsewhere.sh")!, configuration: answered)
        }
        await #expect(throws: ClaudeFetch.Failure.download("HTTP 404")) {
            _ = try await ClaudeFetch.downloaded(from: URL(string: "https://claude.ai/missing.sh")!, configuration: answered)
        }
    }

    @Test func whatIsNotTheInstallersScriptIsNotRun() async {
        let page = ClaudeFetch(claude: claude, home: home, download: { Data("<html>touch \(home.path)/ran</html>".utf8) })
        await #expect(throws: ClaudeFetch.Failure.script("no shell script")) { try await page.run() }
        let huge = ClaudeFetch(claude: claude, home: home, download: { Data(count: ClaudeFetch.largest + 1) })
        await #expect(throws: ClaudeFetch.Failure.script("\(ClaudeFetch.largest + 1) bytes")) { try await huge.run() }
        #expect(!FileManager.default.fileExists(atPath: home.appending(path: "ran").path))
    }

    @Test func aDownloadThatFailsIsSaidAsOne() async {
        let offline = ClaudeFetch(claude: claude, home: home, download: { throw URLError(.notConnectedToInternet) })
        await #expect(throws: ClaudeFetch.Failure.self) { try await offline.run() }
    }

    @Test func onlyTheRealStoresMindOnTheInstallersPathFetches() {
        let standard = NativeBrain.Configuration.defaultClaude
        #expect(ClaudeFetch.applies(claude: standard, memory: false))
        #expect(!ClaudeFetch.applies(claude: standard, memory: true))
        #expect(!ClaudeFetch.applies(claude: URL(fileURLWithPath: "/tmp/fake-claude"), memory: false))
    }
}

/// The fetch in the mind's start.
@Suite struct HubFetchTests {
    private final class Fetched: Sendable {
        let runs = OSAllocatedUnfairLock(initialState: 0)
        let logins = OSAllocatedUnfairLock(initialState: 0)
    }

    private func hub(_ h: HubRig, needed: Bool, seen: Fetched, run: @escaping @Sendable () async throws -> Void = {}) -> HubMind {
        let configuration = h.configuration
        return HubMind(database: h.db, device: h.hubID, endpoint: "127.0.0.1:1", probe: Confirming(), brain: h.brain,
                       login: { seen.logins.withLock { $0 += 1 }; return await MindLogin.check(configuration) },
                       fetch: HubMind.Fetch(needed: { needed }, run: { seen.runs.withLock { $0 += 1 }; try await run() }),
                       model: { .sonnet }, timing: fast, poll: .milliseconds(100))
    }

    @Test func aFetchThatFailsStopsTheMindBeforeClaudeCodeIsAskedOrTheLeaseClaimed() async throws {
        let h = try HubRig(), seen = Fetched()
        let hub = hub(h, needed: true, seen: seen) { throw ClaudeFetch.Failure.installer(1, "no network") }
        try await h.phoneSays("hello")
        await hub.turnOn()
        #expect(await eventually { await hub.snapshot().phase == .stopped(.fetch("the installer exited 1: no network")) })
        try await Task.sleep(for: .seconds(0.5))
        #expect(seen.runs.withLock { $0 } == 1)
        #expect(seen.logins.withLock { $0 } == 0)
        #expect(await h.lease() == nil)
        #expect(h.rig.launches.isEmpty)
        await hub.turnOff()
    }

    @Test func aMindFetchesOnceSaysSoAndThenStartsAsEver() async throws {
        let h = try HubRig(), seen = Fetched()
        let gate = OSAllocatedUnfairLock(initialState: false)
        let hub = hub(h, needed: true, seen: seen) { while !gate.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(20)) } }
        await hub.turnOn()
        #expect(await eventually { await hub.snapshot().phase == .fetching })
        #expect(seen.logins.withLock { $0 } == 0)
        #expect(await h.lease() == nil)
        gate.withLock { $0 = true }
        #expect(await eventually { await hub.snapshot().phase == .answering })
        #expect(seen.runs.withLock { $0 } == 1)
        await hub.turnOff()
    }

    @Test func aMacWithClaudeCodeFetchesNothing() async throws {
        let h = try HubRig(), seen = Fetched()
        let hub = hub(h, needed: false, seen: seen)
        await hub.turnOn()
        #expect(await eventually { await hub.snapshot().phase == .answering })
        #expect(seen.runs.withLock { $0 } == 0)
        await hub.turnOff()
    }

    @Test func theSwitchTurnedOffMidFetchClaimsNothingAfterIt() async throws {
        let h = try HubRig(), seen = Fetched()
        // A fetch that would run a minute: the switch going off cancels it, and returns only
        // once it has ended, so a switch turned on again never fetches beside it.
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let hub = hub(h, needed: true, seen: seen) {
            do { try await Task.sleep(for: .seconds(60)) } catch { cancelled.withLock { $0 = true }; throw error }
        }
        await hub.turnOn()
        #expect(await eventually { await hub.snapshot().phase == .fetching })
        let began = ContinuousClock.now
        await hub.turnOff()
        #expect(ContinuousClock.now - began < .seconds(10))
        #expect(cancelled.withLock { $0 })
        try await Task.sleep(for: .seconds(0.5))
        #expect(await hub.snapshot().phase == .off)
        #expect(seen.logins.withLock { $0 } == 0)
        #expect(await h.lease() == nil)
    }
}
