import ImageIO
import TopoAuth
import TopoCore
import TopoCoreTesting
import XCTest

@testable import Topo

/// The one place a login's end is heard (`LoginLife`): the epoch work begun under a login checks,
/// the teardowns features register, and the paths that end a login reaching both.
@MainActor
final class LoginLifeTests: XCTestCase {
    func testAnEpochIsCurrentUntilTheLoginEnds() {
        let login = LoginLife()
        let before = login.epoch
        XCTAssertTrue(before.isCurrent)
        login.moveEpoch()
        XCTAssertFalse(before.isCurrent, "work from the ended login would still be kept")
        XCTAssertTrue(login.epoch.isCurrent, "work of the next login would be dropped")
    }

    /// Work begun after a sign-out's first step, while the sign-out is under way, is not current
    /// once the teardowns run.
    func testWorkBegunDuringTheSignOutIsNotCurrentAfterTheTeardowns() {
        let login = LoginLife()
        login.moveEpoch()
        let during = login.epoch
        XCTAssertTrue(during.isCurrent)
        login.runTeardowns()
        XCTAssertFalse(during.isCurrent, "work begun during the sign-out would land after its teardowns and keep what it made")
    }

    /// A takeover ends the login and its role change brings up the viewer's screen, whose arrival
    /// follows: the teardowns run once between them. An arrival nothing ended the login before, a
    /// launch that finds itself a viewer, runs them itself, once.
    func testATakeoverAndTheArrivalAfterItRunTheTeardownsOnce() async {
        func arrival(_ login: LoginLife) -> ViewerArrival {
            ViewerArrival(moveEpoch: { login.moveEpoch() }, forgetShares: {}, holdsLogin: { false }, demoteHarness: {},
                          forgetMemory: {}, loginStands: { login.standing }, runTeardowns: { login.runTeardowns() },
                          forgetSurfaces: {}, forgetConnections: {}, forgetLogin: {})
        }
        let taken = LoginLife()
        var ran = 0
        taken.onEnd { ran += 1 }
        await Takeover(moveEpoch: { taken.moveEpoch() }, forgetShares: {}, demoteHarness: {}, acceptDemotion: {}, stopSpeaking: {},
                       forgetMemory: {}, runTeardowns: { taken.runTeardowns() }, forgetSurfaces: {}, forgetConnections: {},
                       forgetLogin: {}).act()
        XCTAssertEqual(ran, 1)
        await arrival(taken).act()
        XCTAssertEqual(ran, 1, "the arrival ran the teardowns the takeover had run")

        let launched = LoginLife()
        var atLaunch = 0
        launched.onEnd { atLaunch += 1 }
        await arrival(launched).act()
        XCTAssertEqual(atLaunch, 1, "a launch that found itself a viewer ended nothing")
    }

    /// A sign-out runs the teardowns at its own step and then moves the phase off signed in at
    /// its last: the phase's follower does not run them, or clear the surfaces, a second time.
    /// Signed in again, a login lost to a refresh runs them once more.
    func testOneSignOutEndsTheLoginOnce() async {
        let login = LoginLife()
        var ran = 0
        login.onEnd { ran += 1 }
        var everything = 0
        let surface = DefaultSurface(store: { nil },
                                     reloader: SurfaceReloader(reloadKind: { _ in }, reloadEverything: { everything += 1 },
                                                               reloadControlKind: { _ in }, reloadEveryControl: {}, schedule: { _, _ in }),
                                     login: login)
        await SignOut(moveEpoch: { login.moveEpoch() }, stopSpeaking: {}, forgetShares: {}, forgetHarness: {}, forgetMemory: {},
                      runTeardowns: { login.runTeardowns() }, forgetSurfaces: {}, forgetConnections: {}, forgetLogin: {}).act()
        XCTAssertEqual(ran, 1)
        // `forgetLogin`'s `SignIn.signOut` moves the phase, which the app's observer hands here.
        surface.follow(from: .signedIn, to: .idle, latest: nil)
        XCTAssertEqual(ran, 1, "the sign-out's teardowns ran a second time at the phase's change")
        XCTAssertEqual(everything, 0, "the surfaces were cleared a second time")
        // The next sign-in: `SignIn.beginning`, then the phase's change.
        login.began()
        surface.follow(from: .idle, to: .signedIn, latest: nil)
        let held = login.epoch
        surface.follow(from: .signedIn, to: .idle, latest: nil)
        XCTAssertEqual(ran, 2, "a login lost after the next sign-in did not end")
        XCTAssertEqual(everything, 1)
        XCTAssertFalse(held.isCurrent)
    }

    /// Once a login's teardowns have run, no epoch is current until the next sign-in, and one
    /// taken in between does not become current with it.
    func testNoEpochIsCurrentBetweenALoginsEndAndTheNextSignIn() {
        let login = LoginLife()
        login.end()
        let between = login.epoch
        XCTAssertFalse(between.isCurrent, "work begun after the teardowns would keep what it made")
        login.began()
        XCTAssertFalse(between.isCurrent, "work begun with no login became the next login's")
        XCTAssertTrue(login.epoch.isCurrent)
    }

    /// A login begins before the cache says signed in, so work begun once it says so — a resident
    /// the foreground launches, before the phase's change has reached its observers — is the
    /// login's and stays current through that change: on a phone's first sign-in of the process,
    /// and after a sign-out.
    func testWorkBegunOnceTheCacheSaysSignedInIsTheLoginsThroughThePhasesChange() async {
        for signedOutFirst in [false, true] {
            let login = LoginLife()
            if signedOutFirst { login.end() }
            let cache = LoginCache(defaults: UserDefaults(suiteName: "login-life-\(UUID().uuidString)")!)
            let signIn = SignIn(login: FoundLogin(), cache: cache)
            signIn.beginning = { login.began() }
            let was = signIn.phase
            XCTAssertNotEqual(was, .signedIn)
            // A boot's refresh finds Claude Code signed in, which the cache did not say.
            await signIn.refresh()
            XCTAssertTrue(cache.isSignedIn)
            // What the launch takes, once the cache says signed in and before the next render.
            let launched = login.epoch
            // What TopoApp's `onChange(of: signIn.phase)` does at that render.
            DefaultSurface(store: { nil }, reloader: SurfaceReloader(reloadKind: { _ in }, reloadEverything: {}, reloadControlKind: { _ in },
                                                                       reloadEveryControl: {}, schedule: { _, _ in }),
                           login: login).follow(from: was, to: signIn.phase, latest: nil)
            XCTAssertTrue(launched.isCurrent, "signed out first: \(signedOutFirst): a launch once the cache said signed in was not the login's")
        }
    }

    /// `SigningOut.midFlight` fails a test whose work never reached its gate, and not one whose
    /// work did.
    func testMidFlightFailsWhenTheWorkNeverReachedItsGate() async {
        var failures: [String] = []
        await SigningOut.midFlight(LoginLife(), reached: { false }, fail: { failures.append($0) })
        XCTAssertEqual(failures.count, 1, "a sign-out with nothing in flight passed")
        await SigningOut.midFlight(LoginLife(), reached: { true }, fail: { failures.append($0) })
        XCTAssertEqual(failures.count, 1, "a sign-out with the work at its gate failed")
    }

    func testTeardownsRunInTheOrderRegisteredAtEveryEnd() {
        let login = LoginLife()
        var ran: [String] = []
        login.onEnd { ran.append("a") }
        login.onEnd { ran.append("b") }
        login.end()
        login.end()
        XCTAssertEqual(ran, ["a", "b", "a", "b"])
    }

    func testAnAwaitingTeardownIsWaitedFor() async {
        let login = LoginLife()
        var done = false
        login.onEnd(awaiting: {
            for _ in 0..<5 { await Task.yield() }
            done = true
        })
        login.end()
        XCTAssertFalse(done)
        await login.tornDown()
        XCTAssertTrue(done)
    }

    /// A teardown runs under the moved epoch: one guarded by `isCurrent` would never run, which is
    /// why the rule is that a teardown never checks it. This one does its work and sees the
    /// epoch of the login it ends already gone.
    func testATeardownRunsUnderTheMovedEpoch() async {
        let login = LoginLife()
        let held = login.epoch
        var sawCurrent: Bool?
        var cleared = false
        login.onEnd {
            sawCurrent = held.isCurrent
            cleared = true
        }
        await SignOut(moveEpoch: { login.moveEpoch() }, stopSpeaking: {}, forgetShares: {}, forgetHarness: {}, forgetMemory: {},
                      runTeardowns: { login.runTeardowns() }, forgetSurfaces: {}, forgetConnections: {}, forgetLogin: {}).act()
        XCTAssertEqual(sawCurrent, false)
        XCTAssertTrue(cleared, "the teardown did not run")
    }

    /// The fourth way a login ends: a refresh at a guest's boot finds it gone (`SignIn.refresh`),
    /// the phase leaves signed in with no sign-out's steps run, and the app's phase observer hands
    /// that to `DefaultSurface.follow`. The activities, the slots' records and the pictures go
    /// with it, as at a sign-out.
    func testALoginLostToARefreshEndsWhatTheLoginHeld() async throws {
        let login = LoginLife()
        // An activity running, with its until task kept.
        let clock = FakeClock()
        let host = FakeActivityHost()
        let keeper = ActivityKeeper(host: host, fetcher: FakeTrackerFetcher([]), sleep: { try await clock.sleep($0) }, now: { clock.date },
                                    login: login)
        let tracker = try XCTUnwrap(ProgressTracker.read(Data(TrackerFixtures.wiki.utf8)).tracker)
        let id = try host.start(TopoActivityAttributes(slot: "job", poll: nil, started: clock.date),
                                ActivityNotice(state: ActivityState(card: TrackerCard(tracker), until: clock.date.addingTimeInterval(600)),
                                               stale: nil, relevance: nil))
        keeper.keep(id)
        XCTAssertEqual(keeper.tasks, 1)
        // A slot's record this phone saved, which is the person's and outlives the login.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("login-life-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = SurfaceStore(folder: folder)
        try store.write(WidgetDocument.read(WidgetTool.example).document, slot: "demo")
        let records = InMemoryRecordDatabase()
        let sync = SurfaceSync(records: { SurfaceRecords(database: records) }, ensureZone: {},
                               store: { store }, runner: "phone", defaults: UserDefaults(suiteName: "login-life-\(UUID().uuidString)")!,
                               login: login)
        let kept = try XCTUnwrap(store.read(slot: "demo")?.document)
        try await SurfaceRecords(database: records).save(SurfaceRecord(slot: "demo", document: kept.text, revision: kept.revision,
                                                                       updated: Date(), runner: "phone"), over: .none)
        // A picture read for a bubble.
        TurnImages.clear()
        defer { TurnImages.clear() }
        TurnImages.endWith(login)
        let image = try XCTUnwrap(TurnImage.find(in: "[Attached in Topo from this phone: an image, kept at /home/topo/shared/n/a.png (1 bytes)]"))
        let png = try XCTUnwrap(PictureFixture.png())
        _ = await TurnImages.load(image, from: TurnImageFiles(data: { _ in png }))
        XCTAssertNotNil(TurnImages.cached(image))

        // Signed in, then a refresh that finds the login gone.
        let cache = LoginCache(defaults: UserDefaults(suiteName: "login-life-\(UUID().uuidString)")!)
        cache.save(ClaudeLoginStatus(loggedIn: true, authMethod: "claude.ai", subscriptionType: "max"))
        let signIn = SignIn(login: GoneLogin(), cache: cache)
        let was = signIn.phase
        XCTAssertEqual(was, .signedIn)
        let held = login.epoch
        await signIn.refresh()
        XCTAssertEqual(signIn.phase, .idle, "the refresh did not take the login away")
        let reloader = SurfaceReloader(reloadKind: { _ in }, reloadEverything: {}, reloadControlKind: { _ in }, reloadEveryControl: {},
                                       schedule: { _, _ in })
        // What TopoApp's `onChange(of: signIn.phase)` does.
        DefaultSurface(store: { store }, reloader: reloader, login: login).follow(from: was, to: signIn.phase, latest: nil)
        await login.tornDown()
        await sync.flush()
        XCTAssertFalse(held.isCurrent, "the login lost to the refresh left its epoch standing")

        XCTAssertEqual(host.ends.count, 1, "the activity outlived the login")
        guard case .end(id, nil, .now) = host.ends[0] else { return XCTFail("\(host.ends)") }
        XCTAssertEqual(keeper.tasks, 0, "a task of the activity outlived the login")
        let surfaces = try await records.records(ofType: SurfaceRecord.type)
        // The slot is the person's, not the login's: its record stays for the next login's
        // follower, and nothing of this login is owed or sent after it.
        XCTAssertEqual(surfaces.filter { SurfaceRecords.Read($0).holds }.map(\.id), [SurfaceRecord.id(slot: "demo")],
                       "a sign-out cleared the person's slot")
        XCTAssertTrue(sync.owed.isEmpty)
        XCTAssertNil(TurnImages.cached(image), "a picture outlived the login")
    }

    /// A credential Claude Code emptied after a refused refresh: a regular file that opens, over
    /// which `auth status` says signed out. The boot's refresh ends the login, the widgets' copy
    /// goes with it, and the end is said with the credential's state, read from the real file
    /// without a byte of it.
    func testAnEmptiedCredentialStillEndsTheLoginAndSaysWhy() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("login-life-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let file = home.appendingPathComponent(".claude/.credentials.json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"claudeAiOauth":{"accessToken":"","refreshToken":"","expiresAt":0}}"#.utf8).write(to: file)
        let life = LoginLife()
        let store = SurfaceStore(folder: home.appendingPathComponent("group"))
        try store.write(WidgetDocument.read(WidgetTool.example).document, slot: "demo")
        let cache = LoginCache(defaults: UserDefaults(suiteName: "login-life-\(UUID().uuidString)")!)
        cache.save(ClaudeLoginStatus(loggedIn: true, authMethod: "claude.ai", subscriptionType: "max"))
        let signIn = SignIn(login: EmptiedLogin(file: file), cache: cache)
        var told: [String] = []
        signIn.refused = { told.append($0) }
        let was = signIn.phase
        await signIn.refresh()
        // What TopoApp's `onChange(of: signIn.phase)` does.
        DefaultSurface(store: { store }, reloader: SurfaceReloader(reloadKind: { _ in }, reloadEverything: {}, reloadControlKind: { _ in },
                                                                     reloadEveryControl: {}, schedule: { _, _ in }),
                       login: life).follow(from: was, to: signIn.phase, latest: nil)
        XCTAssertEqual(signIn.phase, .idle)
        XCTAssertEqual(store.slots(), [])
        XCTAssertEqual(told, ["login: ended: claude auth status at a guest boot said signed out; the credentials file is there and opens"])
    }
}

/// A Claude Code that emptied its credential after a refused refresh: `auth status` says signed
/// out, and the device looks at the real file.
private struct EmptiedLogin: ClaudeLogin {
    let file: URL
    func prepare(progress: @escaping @Sendable (String) -> Void) async throws {}
    func begin(_ heard: @escaping @Sendable (LoginEvent) -> Void) async throws -> any LoginAttempt { throw CancellationError() }
    func status() async throws -> ClaudeLoginStatus { ClaudeLoginStatus(loggedIn: false) }
    func logout() async -> Bool { true }
    func discardCredential() {}
    func credential() async -> String { GuestLogin.credential(at: file) }
}

/// A Claude Code signed in with Claude.ai.
private struct FoundLogin: ClaudeLogin {
    func prepare(progress: @escaping @Sendable (String) -> Void) async throws {}
    func begin(_ heard: @escaping @Sendable (LoginEvent) -> Void) async throws -> any LoginAttempt { throw CancellationError() }
    func status() async throws -> ClaudeLoginStatus { ClaudeLoginStatus(loggedIn: true, authMethod: "claude.ai", subscriptionType: "max") }
    func logout() async -> Bool { true }
    func discardCredential() {}
}

/// A Claude Code whose login has gone: `auth status` says signed out.
private struct GoneLogin: ClaudeLogin {
    func prepare(progress: @escaping @Sendable (String) -> Void) async throws {}
    func begin(_ heard: @escaping @Sendable (LoginEvent) -> Void) async throws -> any LoginAttempt { throw CancellationError() }
    func status() async throws -> ClaudeLoginStatus { ClaudeLoginStatus(loggedIn: false) }
    func logout() async -> Bool { true }
    func discardCredential() {}
}

private enum PictureFixture {
    /// A one-pixel PNG.
    static func png() -> Data? {
        guard let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let image = context.makeImage() else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
