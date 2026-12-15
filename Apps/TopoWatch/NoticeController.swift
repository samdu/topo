import SwiftUI
import UserNotifications
import WatchKit

/// A notice on the watch (`docs/plans/notifications.md`): the long look of a `topo.notice`
/// notification, its title and its body, with the buttons its payload names. They are set in
/// `didReceive(_:)`, the one moment the controller may change them, from the payload
/// `NoticeButtons` reads whole, and none from one it refuses; a button that opens something is
/// left out, since a foreground action runs on the device it was tapped on. The interface takes no
/// touches (`isInteractive` is false), so nothing on it runs code on the watch: a button is an
/// action the system hands on.
final class NoticeController: WKUserNotificationHostingController<NoticeView> {
    private var heading = ""
    private var text = ""

    override var body: NoticeView { NoticeView(heading: heading, text: text) }

    override func didReceive(_ notification: UNNotification) {
        heading = notification.request.content.title
        text = notification.request.content.body
        notificationActions = NoticeButtons.actions(for: notification, on: .watch)
        setNeedsBodyUpdate()
    }
}

struct NoticeView: View {
    let heading: String
    let text: String

    var body: some View {
        VStack(alignment: .leading) {
            Text(heading).font(.headline)
            if !text.isEmpty { Text(text) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
