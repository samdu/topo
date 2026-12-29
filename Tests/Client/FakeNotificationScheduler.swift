import Foundation
@testable import Topo

/// The suites' `NotificationScheduler`: everything kept as values, nothing reaching
/// `UNUserNotificationCenter`.
final class FakeNotificationScheduler: NotificationScheduler, @unchecked Sendable {
    private let lock = NSLock()
    var scheduled: [PendingNotification] = []
    /// The buttons each notification scheduled with them carried, by its id.
    var buttons: [String: NoticeButtons] = [:]
    func schedule(id: String, title: String, body: String?, at: Date, buttons: NoticeButtons?) async throws {
        lock.withLock {
            scheduled.append(PendingNotification(id: id, title: title, due: at))
            if let buttons { self.buttons[id] = buttons }
        }
    }
    func pending() async -> [PendingNotification] {
        lock.withLock { scheduled + [PendingNotification(id: "someone-else", title: "not ours", due: nil)] }
    }
    func cancel(id: String) async -> Bool {
        lock.withLock {
            let before = scheduled.count
            scheduled.removeAll { $0.id == id }
            return scheduled.count < before
        }
    }
    var shown: [DeliveredNotification] = []
    func delivered() async -> [DeliveredNotification] {
        lock.withLock { shown }
    }
    func standing() async -> NotificationStanding {
        NotificationStanding(authorization: "allowed", alerts: "on (banners that leave by themselves)", sound: "off", lockScreen: "on",
                             notificationCenter: "on", timeSensitive: "not available", scheduledSummary: "off", previews: "when unlocked")
    }
}
