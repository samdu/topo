import Foundation
import UserNotifications

/// A response to a notice (`topo.notice`, `docs/plans/notifications.md`) as the line it writes:
/// a press of one of its buttons or its dismissal, with the notice's id, the button's and a
/// status, and never a title or a body. The line is all a tap does: no answer is recorded and no
/// button acts. A tap on the notification itself opens Topo, as any notification's does, and
/// writes nothing.
enum NoticeTaps {
    /// The line a response writes, or nil for one that is not a notice's button or dismissal.
    /// A button the notice's payload does not name, or a payload not whole, is said as `unknown`
    /// with no button. A hub notice is named by the id its push carries, not the notification's,
    /// which the system chose, and its buttons by their place.
    static func line(category: String, notification: String, action: String, userInfo: [AnyHashable: Any],
                     at time: Date) -> SurfaceStore.NoticeTap? {
        guard category == NoticeButtons.category, action != UNNotificationDefaultActionIdentifier else { return nil }
        let hub = NoticeButtons.hubPushFields(userInfo)
        let buttons = NoticeButtons.read(userInfo: userInfo, notification: notification) ?? hub.flatMap(NoticeButtons.read(pushFields:))
        let notice = hub.flatMap(NoticeButtons.hubNotice(pushFields:)) ?? notification
        if action == UNNotificationDismissActionIdentifier {
            return SurfaceStore.NoticeTap(time: time, notice: notice, button: nil, kind: "dismiss", status: "dismissed")
        }
        let button = buttons?.button(identifier: action)
        return SurfaceStore.NoticeTap(time: time, notice: notice, button: button?.id, kind: "answer",
                                      status: button == nil ? "unknown" : "tapped")
    }
}
