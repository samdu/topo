import BackgroundTasks
import Foundation
import TopoCore

/// The phone's copy of the hub's slots: each `Surface` record a hub saved (its `runner` a device
/// the directory says is a `mac`, `DeviceDirectory.isHub`), kept in the app group by the follower
/// the watch uses (`SurfaceCache`, following `.hubs`), so a widget the hub's mind wrote is drawn
/// with Topo closed and nothing asked of the phone. The phone's own slots stay its own: a record
/// it saved is never taken back from the record, and a slot it owes a write (`SurfaceSync.pending`)
/// keeps its own document over a hub's record until the phone's save replaces it.
///
/// Fetched when Topo comes to the front and at each sign-in, on the `Surface` push
/// (`SurfacePush`), and on a background refresh asked for 30 minutes on (`refreshIdentifier`),
/// one at a time (`SurfaceFetches`); only while signed in, since a signed-out phone's group is
/// empty and stays so. A sign-out forgets the feed's token and the slots followed, so the next
/// login reads the feed from the start.
@MainActor
enum PhoneSurfaces {
    /// The background refresh's task, permitted in the Info.plist.
    nonisolated static let refreshIdentifier = "zone.hexagon.topo.surfaces"

    static let fetches = SurfaceFetches(fetch: { await fetch() }, schedule: { schedule(at: $0) })

    /// Registers the sign-out's forgetting. Called once at launch, so a sign-out in a process
    /// that never fetched still forgets.
    static func install(login: LoginLife = .shared, defaults: UserDefaults = .standard) {
        login.onEnd { SurfaceCache.forget(defaults) }
    }

    /// How the phone follows: its own device id, the directory's word on a runner, what it owes,
    /// and its login.
    static func hubs(me: String = DeviceIdentity.current.rawValue, records: @escaping @MainActor () -> any RecordDatabase = { AppRecords.database() },
                     sync: SurfaceSync = .shared, login: LoginLife = .shared,
                     signedIn: @escaping @MainActor () -> Bool = { LoginCache.standard.isSignedIn }) -> SurfaceCache.Hubs {
        SurfaceCache.Hubs(
            me: me,
            isHub: { try await DeviceDirectory(database: records()).isHub(DeviceID($0)) },
            owes: { sync.pending.contains($0) },
            login: {
                let epoch = login.epoch
                return { epoch.isCurrent && signedIn() }
            })
    }

    private static func fetch() async {
        guard LoginCache.standard.isSignedIn, let store = SurfaceStore.shared() else { return }
        await SurfaceCache(records: SurfaceRecords(database: AppRecords.database()), store: store, following: .hubs(hubs())).fetch()
    }

    /// Asks for the next background refresh. A refusal (the person turned Background App Refresh
    /// off, or a simulator) leaves the push and the front.
    private static func schedule(at date: Date) {
        let request = BGAppRefreshTaskRequest(identifier: refreshIdentifier)
        request.earliestBeginDate = date
        // On iOS 27 the throwing submit is deprecated (`ContinuedTurns.Scheduler`); nothing waits
        // on the answer either way.
        if #available(iOS 27, *) {
            BGTaskScheduler.shared.submitTaskRequest(request) { _ in }
        } else {
            try? BGTaskScheduler.shared.submit(request)
        }
    }
}
