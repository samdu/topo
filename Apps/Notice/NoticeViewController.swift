import UIKit
import UserNotifications
import UserNotificationsUI

/// The phone's notice interface (`TopoNotice`, `docs/plans/notifications.md`): the system opens
/// it on a press of a `topo.notice` notification, with the notification's own title and body
/// shown below it. All it does is set the notification's buttons from the payload `NoticeButtons` reads
/// whole, and none from one it refuses. It handles no action itself, so the
/// system hands a tapped button to the app; it reaches no network and holds no app group.
final class NoticeViewController: UIViewController, UNNotificationContentExtension {
    func didReceive(_ notification: UNNotification) {
        extensionContext?.notificationActions = NoticeButtons.actions(for: notification, on: .phone)
    }
}
