import AppKit
import OSLog
import ServiceManagement
import Sparkle
import TopoMind

/// The hub's updates (`docs/hub.md`, *Updates*): Sparkle asks the feed in the hub's property list
/// (`SUFeedURL`) an hour after it last asked, takes an archive by its own rule (signed by the key
/// beside the feed, `SUPublicEDKey`, or an app signed by this hub's own Developer ID identity),
/// downloads it without asking, and hands the install here, which runs it the first time it
/// finds the mind at rest, whether Sparkle or a person at its window asked for it. A hub built with no feed, and one on the in-memory store, ask nothing
/// (`HubLaunch.updates`).
@MainActor @Observable
final class HubUpdates: NSObject, SPUUpdaterDelegate {
    private nonisolated static let log = Logger(subsystem: "zone.hexagon.topo.hub", category: "updates")

    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    /// Installs the downloaded update and relaunches, with no window: Sparkle's own block, kept
    /// until the mind rests.
    @ObservationIgnored private var install: (() -> Void)?
    @ObservationIgnored private var kept = false
    @ObservationIgnored private var watch: Task<Void, Never>?
    private(set) var runs = false
    /// The version downloaded and waiting for the mind to rest, for the log.
    private(set) var waiting: String?

    /// `resting` is asked every 10 s while a downloaded update waits, on a timer of the updater's
    /// own: a hub whose own start is failing still takes the release that mends it.
    func start(launch: HubLaunch, environment: [String: String], resting: @escaping @MainActor () async -> Bool) {
        guard controller == nil, launch.updates(feed: Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String) else { return }
        kept = HubInstance.isKept(environment: environment)
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
        runs = true
        watch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard let self, self.install != nil else { continue }
                self.settle(resting: await resting())
            }
        }
    }

    /// The menu's row: Sparkle's own windows, for a person at this Mac.
    func check() { controller?.checkForUpdates(nil) }

    /// With whether the mind rests (`HubMind.rests`): a downloaded update is installed then and
    /// not under a turn.
    func settle(resting: Bool) {
        guard resting, let install else { return }
        self.install = nil
        Self.log.notice("updates: the mind rests; installing \(self.waiting ?? "the update", privacy: .public)")
        install()
    }

    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem, immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        hold(item, until: immediateInstallHandler)
        return true
    }

    /// Every install passes here once, the one a person asked for at Sparkle's window ("Install
    /// and Relaunch") and the one `settle` began alike: it waits for the mind's rest as the
    /// download did, so no install ends a pass.
    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem, untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        hold(item, until: installHandler)
        return true
    }

    private func hold(_ item: SUAppcastItem, until install: @escaping () -> Void) {
        self.install = install
        waiting = item.displayVersionString
        Self.log.notice("updates: \(item.displayVersionString, privacy: .public) (\(item.versionString, privacy: .public)) is ready; waiting for the mind to rest")
    }

    /// A kept hub leaves the mark its relaunch hands back by (`handBack`).
    func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
        guard kept else { return }
        UserDefaults.standard.set(true, forKey: HubInstance.handBackKey)
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        let error = error as NSError
        // Nothing newer in the feed is an abort to Sparkle and no fault.
        guard error.domain != SUSparkleErrorDomain || error.code != 1001 else { return }
        Self.log.error("updates: \(error.domain, privacy: .public) \(error.code, privacy: .public): \(error.localizedDescription, privacy: .public)")
    }

    /// How long the hand-back waits for launchd: past the 60 s it holds a job that ran under its
    /// minimum, and no longer, since a hub that waits for ever is no hub.
    private nonisolated static let handBackBound: TimeInterval = 90

    /// At a hub's first line. The updater relaunches the hub itself, which is no launch of
    /// launchd's, so nothing would start that hub again after a crash: where the hub it replaced
    /// was the kept one and left the mark, this launch asks launchd to start the agent and exits,
    /// having started nothing. A start launchd refuses, or does not answer within `handBackBound`,
    /// leaves this launch to run as the hub; a kept hub launchd starts after that asks this one
    /// to quit (`HubSingle.settle`).
    static func handBack(environment: [String: String], defaults: UserDefaults = .standard) {
        let marked = defaults.bool(forKey: HubInstance.handBackKey)
        guard marked else { return }
        defaults.removeObject(forKey: HubInstance.handBackKey)
        let registered = SMAppService.agent(plistName: HubInstance.agentPlist).status == .enabled
        guard HubInstance.handsBack(marked: marked, kept: HubInstance.isKept(environment: environment), registered: registered) else { return }
        let start = Process()
        start.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        start.arguments = ["kickstart", "gui/\(getuid())/\(HubInstance.agentLabel)"]
        // launchd answers a kickstart once the job is running, and holds one for a job that ran
        // under its minimum (60 s) until that is up; a job it cannot start it never answers.
        let done = DispatchSemaphore(value: 0)
        start.terminationHandler = { _ in done.signal() }
        do {
            try start.run()
        } catch {
            log.error("updates: launchctl could not be run (\(String(describing: error), privacy: .public)); this launch runs as the hub")
            return
        }
        guard done.wait(timeout: .now() + handBackBound) == .success else {
            start.terminate()
            log.error("updates: launchd did not answer within \(Int(handBackBound), privacy: .public) s; this launch runs as the hub")
            return
        }
        guard start.terminationStatus == 0 else {
            log.error("updates: launchd did not start the kept hub (launchctl \(start.terminationStatus, privacy: .public)); this launch runs as the hub")
            return
        }
        log.notice("updates: updated; the kept hub is started and this launch exits")
        exit(0)
    }
}
