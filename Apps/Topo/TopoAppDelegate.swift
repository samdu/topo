import UIKit
import UserNotifications

/// The app delegate the SwiftUI app adapts, for the UIKit callbacks SwiftUI has no spelling of:
/// iOS relaunching the app because the models' background session finished, and a silent push
/// saying the log moved, and a notification `topo notify` scheduled arriving while the app is in
/// front. It holds no state of its own; each callback hands off to what owns it.
final class TopoAppDelegate: NSObject, UIApplicationDelegate, @preconcurrency UNUserNotificationCenterDelegate {
    @MainActor
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // No permission to ask for: a content-available push needs the device token and nothing
        // from the person.
        application.registerForRemoteNotifications()
        // Being the delegate asks for nothing; it is what shows a notification that comes due
        // while the app is in front, which iOS would otherwise drop.
        UNUserNotificationCenter.current().delegate = self
        // The notices' one category, which asks for nothing: a notice's buttons are its own
        // notification's, set where it is drawn (`NoticeButtons`).
        UNUserNotificationCenter.current().setNotificationCategories([NoticeButtons.registeredCategory()])
        return true
    }

    /// A notice's button pressed or the notice dismissed, as the system hands it to the app: one
    /// line in the notices' taps (`NoticeTaps`), and nothing more. Any other response, a tap on a
    /// notification itself among them, writes nothing, and the system opens Topo for it. On the
    /// main actor, and answered there: UIKit traps a response's completion called off the main
    /// thread, which the `async` form of this method does once it has run off it.
    @MainActor
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        defer { completionHandler() }
        let request = response.notification.request
        guard let tap = NoticeTaps.line(category: request.content.categoryIdentifier, notification: request.identifier,
                                        action: response.actionIdentifier, userInfo: request.content.userInfo, at: Date()) else { return }
        try? SurfaceStore.shared()?.appendNoticeTap(tap)
    }

    /// A notification `topo notify` scheduled, come due with the app in front: shown as it would
    /// be with the app away. The silent pushes that wake the loop are not notifications and never
    /// come here.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification)
        async -> UNNotificationPresentationOptions {
        // A reply's alert with Topo in front: the reply is on the screen.
        ReplyPush.isReply(notification.request.content.userInfo) ? [] : Self.inFront
    }

    /// How a notification that comes due with the app in front is shown.
    nonisolated static let inFront: UNNotificationPresentationOptions = [.banner, .list, .sound]

    /// Touching `ModelDownloads.shared` recreates the session under its identifier, which is what
    /// reconnects the delegate; the finished files are then delivered to it and admitted, and the
    /// handler is called after.
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard identifier == ModelDownloads.identifier else { completionHandler(); return }
        Task { @MainActor in
            ModelDownloads.shared.completion = completionHandler
            ModelDownloads.shared.start()
        }
    }

    /// A subscription of ours firing, matched by its id and handed to whoever owns it: `TurnPush`
    /// to the answering screen, which runs the loop's next pass now, `NotePush` to the memory,
    /// which syncs the folder, and `SurfacePush` to the person's slots (`PhoneSurfaces`). The first
    /// two reach nothing when no screen has installed their handler; the last fetches only while
    /// signed in. None ever reaches another's.
    ///
    /// Beside whichever it is, what a hub posted for a running activity is applied (`ActivityWakes`):
    /// the system holds only the newest silent push, so an activity's may have been replaced by
    /// this one. Beside and not after, since the system gives the whole wake 30 seconds.
    @MainActor
    func application(_ application: UIApplication,
                     didReceiveRemoteNotification userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        let posts = Task { await activities() }
        let result = await handle(userInfo)
        return await posts.value ? .newData : result
    }

    /// What a push has the activities do: a suite stands in for it.
    @MainActor var activities: @MainActor () async -> Bool = { await ActivityWakes.shared.pass(via: "push") }

    @MainActor
    private func handle(_ userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        if TurnPush.isOurs(userInfo) {
            guard let handler = PushWake.handler else { return .noData }
            await handler()
            return .newData
        }
        if NotePush.isOurs(userInfo) {
            guard let handler = MemoryWake.handler else { return .noData }
            await handler()
            return .newData
        }
        // A `Surface` record saved or cleared, by any device: the person's slots read into the
        // group. It wakes for the phone's own saves too, which the group already holds.
        if SurfacePush.isOurs(userInfo) {
            await PhoneSurfaces.fetches.pushed()
            return .newData
        }
        // A hub's call for this phone, or its alert, which wakes the same read of the slot.
        if let via = RemotePushes.kind(userInfo) {
            await RemoteCallRunner.shared.check(via: via)
            return .newData
        }
        return .noData
    }

    func application(_ application: UIApplication,
                     didFailToRegisterForRemoteNotificationsWithError error: any Error) {
        // Nothing to do and nothing to say: without a token the loop answers on its interval.
    }
}

/// Who a silent push wakes.
///
/// The screen that is answering installs a handler while its answering loop runs and takes it
/// away when the loop ends, so a push that arrives after sign-out or a takeover reaches nothing.
/// A wake is a nudge to a loop that is already running, never a way for the log to start a
/// harness nobody is watching.
@MainActor
enum PushWake {
    /// Installed by the answering screen. Nil whenever no screen is answering.
    static var handler: (@MainActor () async -> Void)?

    static func install(_ handler: @escaping @MainActor () async -> Void) {
        self.handler = handler
    }

    static func remove() {
        handler = nil
    }
}
