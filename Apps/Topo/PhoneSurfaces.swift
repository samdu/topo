import BackgroundTasks
import Foundation
import TopoAuth
import TopoCore
import TopoIdentity

/// The phone's copy of the person's slots: every `Surface` record, whoever saved it — the hub's
/// mind, another phone, this phone's own write come back, a toggle tapped anywhere — kept in the
/// app group by the follower the watch uses (`SurfaceCache`), so a widget written on any device is
/// drawn here with Topo not open and nothing asked of the phone (a Topo force-quit from the app
/// switcher is given no silent push or background refresh by iOS, and follows at its next launch). A record is kept at its revision,
/// the slot's one revision on every device. A slot the phone owes a write its record does not
/// have yet (`SurfaceSync.pending`) keeps what the phone wrote, which is newer than the record,
/// until the phone's save replaces the record; it is asked for by name at the next fetch.
///
/// Fetched when Topo comes to the front and at each sign-in, on the `Surface` push
/// (`SurfacePush`), and on a background refresh asked for 30 minutes on (`refreshIdentifier`),
/// one at a time (`SurfaceFetches`); only while signed in, since a signed-out phone's group is
/// empty and stays so. A sign-out forgets the feed's token, so the next login reads the feed from
/// the start and brings the person's slots back.
@MainActor
enum PhoneSurfaces {
    /// The background refresh's task, permitted in the Info.plist.
    nonisolated static let refreshIdentifier = TopoIdentity.current.surfacesTask

    static let fetches = SurfaceFetches(fetch: { await fetch() }, schedule: { date in
        // A signed-out phone's group is empty and stays so: no refresh is asked for it.
        guard LoginCache.standard.isSignedIn else { return }
        schedule(at: date)
    })

    /// Registers the sign-out's forgetting. Called once at launch, so a sign-out in a process
    /// that never fetched still forgets.
    static func install(login: LoginLife = .shared, defaults: UserDefaults = .standard) {
        login.onEnd { SurfaceCache.forget(defaults) }
    }

    /// How the phone follows: its own device id, what it owes, and its login.
    static func writer(me: String = DeviceIdentity.current.rawValue, sync: SurfaceSync = .shared, login: LoginLife = .shared,
                       signedIn: @escaping @MainActor () -> Bool = { LoginCache.standard.isSignedIn }) -> SurfaceCache.Writer {
        SurfaceCache.Writer(
            me: me,
            owes: { sync.pending.contains($0) },
            mark: { sync.writes.mark($0) },
            marks: { sync.writes.allMarks },
            login: {
                let epoch = login.epoch
                return { epoch.isCurrent && signedIn() }
            })
    }

    private static func fetch() async {
        guard LoginCache.standard.isSignedIn, let store = SurfaceStore.shared() else { return }
        await SurfaceCache(records: SurfaceRecords(database: AppRecords.database()), store: store, writer: writer(), relisted: nil).fetch()
    }

    /// Asks for the next background refresh. A refusal (the person turned Background App Refresh
    /// off, or a simulator) leaves the push and the front.
    private static func schedule(at date: Date) {
        // On iOS 27 the throwing submit is deprecated, and the completion-handler form is not
        // called from the main thread (`BGTaskScheduler.h`, `ContinuedTurns.Scheduler`); nothing
        // waits on the answer either way.
        if #available(iOS 27, *) {
            DispatchQueue.global(qos: .utility).async {
                let request = BGAppRefreshTaskRequest(identifier: refreshIdentifier)
                request.earliestBeginDate = date
                BGTaskScheduler.shared.submitTaskRequest(request) { _ in }
            }
        } else {
            let request = BGAppRefreshTaskRequest(identifier: refreshIdentifier)
            request.earliestBeginDate = date
            try? BGTaskScheduler.shared.submit(request)
        }
    }
}
