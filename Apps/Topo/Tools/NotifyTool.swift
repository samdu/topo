import Foundation
import TopoTools
import UserNotifications

struct PendingNotification: Sendable, Equatable {
    var id: String
    var title: String
    var due: Date?
}

/// A notification that has been shown and is still in Notification Center.
struct DeliveredNotification: Sendable, Equatable {
    var id: String
    var title: String
    var at: Date
}

/// What the person allows Topo's notifications to do, in the words `topo notify settings` says.
struct NotificationStanding: Sendable, Equatable {
    var authorization: String
    var alerts: String
    var sound: String
    var lockScreen: String
    var notificationCenter: String
    var timeSensitive: String
    var scheduledSummary: String
    var previews: String
}

/// The notifications Topo has scheduled: `UNUserNotificationCenter` on the phone, a fake in the suites.
protocol NotificationScheduler: Sendable {
    /// `buttons` puts it in the notices' category with its payload (`NoticeButtons`), whose
    /// notice is `id`.
    func schedule(id: String, title: String, body: String?, at: Date, buttons: NoticeButtons?) async throws
    func pending() async -> [PendingNotification]
    /// Whether there was one with that id to cancel.
    func cancel(id: String) async -> Bool
    /// The ones shown and not yet cleared.
    func delivered() async -> [DeliveredNotification]
    func standing() async -> NotificationStanding
}

/// `topo notify`: a notification on this phone, now or later. Only Topo's own are listed or
/// cancelled. `settings` reads what the person allows and asks for nothing.
struct NotifyTool: Tool {
    let scheduler: any NotificationScheduler
    let authorizer: any Authorizer
    let broker: PermissionBroker
    var now: @Sendable () -> Date = { Date() }
    var makeID: @Sendable () -> String = { "topo-" + UUID().uuidString.prefix(8).lowercased() }
    /// The notices' taps the app has kept (`NoticeTaps`), oldest first; nil where the process has
    /// no app group, which keeps none, so that is never said as no tap.
    var taps: @Sendable () -> [SurfaceStore.NoticeTap]? = { SurfaceStore.shared()?.noticeTaps() }
    /// Whether `--action` and `--unlock` are refused (`NoticeButtons.held`); the suites set it to
    /// reach the buttons' own path.
    var buttonsHeld: Bool = NoticeButtons.held

    static let heldRefusal = "notification buttons are held until next sprint, when the watch can answer; send it without --action and --unlock"

    /// Every id Topo schedules starts with this, and only those are listed or cancelled.
    static let prefix = "topo-"

    let name = "notify"
    let summary = "a notification on this phone, now or at a time; list or cancel the ones pending; what the person allows"
    let usage = """
    topo notify TITLE [BODY] [--action ID:TITLE]... [--unlock] [--at DATE | --in SPAN]
                                        a notification now, at DATE, or after SPAN (90s, 15m, 2h, 1d)
    topo notify list                    the ones pending, id first
    topo notify cancel ID               cancel one
    topo notify delivered               the ones shown and still in Notification Center, newest first
    topo notify settings                what the person allows: alerts, sound, the lock screen, summaries
    topo notify taps                    the buttons pressed and the notices swiped away, newest first

    A notification is not titled list, cancel, delivered, settings or taps: those words are the forms above.
    --action ID:TITLE is a button, up to 4: ID 1 to 16 lowercase letters and digits, TITLE 1 to 32
    characters. The buttons show when the notification is pressed open. A tap on one answers
    nothing and runs nothing: the phone keeps a line saying it was pressed, which taps lists.
    --unlock sets every button's unlock flag: on the phone a tap asks for it to be unlocked first.
    --action and --unlock are refused in every build: a notice's buttons are held until the watch can answer.
    settings and taps ask for no permission.

    DATE is 2026-09-27T14:30 (the phone's time zone) or 2026-09-27T14:30:00-07:00.
    """

    enum Call: Equatable {
        case list
        case cancel(id: String)
        case delivered
        case settings
        case taps
        /// Due at `at`, or `after` seconds from when it is scheduled, or now when neither.
        case schedule(title: String, body: String?, at: Date?, after: TimeInterval?, buttons: [NoticeButtons.Button])
    }

    func run(_ arguments: [String]) async -> ToolReply {
        await PhoneTool.run({ $0 == .settings || $0 == .taps ? nil : authorizer }, broker: broker, usage: usage, parse: { try parse(arguments) }) { call in
            switch call {
            case .delivered:
                // Every one: the system hands an app only its own, and those iCloud delivered carry
                // ids Topo did not choose.
                let lines = await scheduler.delivered().sorted { $0.at > $1.at }
                    .map { PhoneTool.line([$0.id, $0.title, "shown " + ToolDates.write($0.at)]) }
                return .ok(PhoneTool.lines(lines, none: "nothing of Topo's is in Notification Center"))
            case .settings:
                return .ok(Self.lines(await scheduler.standing()).joined(separator: "\n") + "\n")
            case .taps:
                guard let kept = taps() else {
                    throw ToolFailure("this build has no app group, so it keeps no notice's taps")
                }
                let lines = kept.reversed().map {
                    PhoneTool.line([$0.notice, $0.button ?? "-", $0.kind, $0.status, "at " + ToolDates.write($0.time)])
                }
                return .ok(PhoneTool.lines(lines, none: "no notice's button has been pressed or swiped away"))
            case .list:
                let lines = await scheduler.pending().filter { $0.id.hasPrefix(Self.prefix) }
                    .sorted { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }
                    .map { PhoneTool.line([$0.id, $0.title, $0.due.map { "at " + ToolDates.write($0) }]) }
                return .ok(PhoneTool.lines(lines, none: "nothing pending"))
            case let .cancel(id):
                guard id.hasPrefix(Self.prefix), await scheduler.cancel(id: id) else {
                    throw ToolFailure("no pending notification of Topo's with the id \(id)")
                }
                return .ok("cancelled: \(id)\n")
            case let .schedule(title, body, at, after, buttons):
                let due = at ?? now().addingTimeInterval(after ?? 1)
                let id = makeID()
                let notice = buttons.isEmpty ? nil : NoticeButtons(notice: id, buttons: buttons)
                try Task.checkCancellation()
                try await scheduler.schedule(id: id, title: title, body: body, at: due, buttons: notice)
                let said = buttons.isEmpty ? nil : "buttons " + buttons.map(\.id).joined(separator: ", ")
                return .ok("scheduled: " + PhoneTool.line([id, title, "at " + ToolDates.write(due), said]) + "\n")
            }
        }
    }

    /// What `topo notify settings` answers: one setting a line.
    static func lines(_ standing: NotificationStanding) -> [String] {
        [
            "authorization: \(standing.authorization)",
            "alerts: \(standing.alerts)",
            "sound: \(standing.sound)",
            "lock screen: \(standing.lockScreen)",
            "notification center: \(standing.notificationCenter)",
            "time sensitive: \(standing.timeSensitive)",
            "scheduled summary: \(standing.scheduledSummary)",
            "previews: \(standing.previews)",
        ]
    }

    /// The call the arguments make, or why they make none: nothing here needs the permission.
    func parse(_ arguments: [String]) throws -> Call {
        let parsed = try Arguments(arguments, options: ["at", "in", "action"], flags: ["unlock"])
        switch parsed.words.first {
        case "delivered" where parsed.words.count == 1:
            try parsed.only([], for: "notify delivered")
            return .delivered
        case "settings" where parsed.words.count == 1:
            try parsed.only([], for: "notify settings")
            return .settings
        case "taps" where parsed.words.count == 1:
            try parsed.only([], for: "notify taps")
            return .taps
        case "delivered", "settings", "taps":
            throw Misuse("notify \(parsed.words[0]) takes nothing more")
        case "list" where parsed.words.count == 1:
            try parsed.only([], for: "notify list")
            return .list
        case "cancel" where parsed.words.count == 2:
            try parsed.only([], for: "notify cancel")
            return .cancel(id: parsed.words[1])
        case "list":
            throw Misuse("notify list takes nothing more")
        case "cancel":
            throw Misuse("notify cancel takes one id")
        case let title? where (1...2).contains(parsed.words.count) && !title.isEmpty:
            guard parsed.options["at"] == nil || parsed.options["in"] == nil else { throw Misuse("notify takes --at or --in, not both") }
            let body = parsed.words.count == 2 ? parsed.words[1] : nil
            if buttonsHeld, parsed.values["action"] != nil || parsed.flags.contains("unlock") {
                throw ToolFailure(Self.heldRefusal)
            }
            let buttons = try Self.buttons(parsed.values["action"] ?? [], unlock: parsed.flags.contains("unlock"))
            if let at = try PhoneTool.date(parsed.options["at"], "--at") {
                guard at.date > now() else { throw ToolFailure("--at \(parsed.options["at"]!) has passed", status: ToolReply.usage) }
                return .schedule(title: title, body: body, at: at.date, after: nil, buttons: buttons)
            }
            if let span = parsed.options["in"] {
                guard let seconds = ToolDates.duration(span) else {
                    throw ToolFailure("--in \(span) is not a span; write it as 90s, 15m, 2h or 1d", status: ToolReply.usage)
                }
                return .schedule(title: title, body: body, at: nil, after: seconds, buttons: buttons)
            }
            return .schedule(title: title, body: body, at: nil, after: nil, buttons: buttons)
        default:
            throw Misuse("notify takes a title, list, cancel, delivered, settings or taps")
        }
    }
}

extension NotifyTool {
    /// The buttons `--action ID:TITLE` names, in order, or why they cannot travel: refused at the
    /// send, so a notification never goes out with a button its payload could not carry.
    /// `unlock` sets every button's unlock flag and nothing more: what a tap that came unlocked
    /// may do is not judged here.
    static func buttons(_ actions: [String], unlock: Bool = false) throws -> [NoticeButtons.Button] {
        guard !actions.isEmpty else {
            if unlock { throw ToolFailure("--unlock is for a notification with buttons; add --action ID:TITLE", status: ToolReply.usage) }
            return []
        }
        let buttons = try actions.map { action in
            guard let colon = action.firstIndex(of: ":") else {
                throw ToolFailure("--action \(action) is not ID:TITLE", status: ToolReply.usage)
            }
            return NoticeButtons.Button(id: String(action[..<colon]), title: String(action[action.index(after: colon)...]), unlock: unlock)
        }
        if let refusal = NoticeButtons.refusal(buttons) { throw ToolFailure(refusal, status: ToolReply.usage) }
        return buttons
    }
}

struct NotificationAuthorizer: Authorizer {
    let name = "Notifications"

    func access() async -> Access {
        switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .notDetermined: .undetermined
        case .denied: .denied
        default: .granted
        }
    }

    func request() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }
}

struct UserNotificationScheduler: NotificationScheduler {
    func schedule(id: String, title: String, body: String?, at due: Date, buttons: NoticeButtons?) async throws {
        let content = UNMutableNotificationContent()
        content.title = title
        if let body { content.body = body }
        content.sound = .default
        if let buttons {
            content.categoryIdentifier = NoticeButtons.category
            content.userInfo = buttons.userInfo
        }
        let seconds = max(1, due.timeIntervalSinceNow)
        let trigger: UNNotificationTrigger = seconds < 3600
            ? UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: false)
            : UNCalendarNotificationTrigger(dateMatching: Calendar.current.dateComponents(
                [.year, .month, .day, .hour, .minute, .second, .timeZone], from: due), repeats: false)
        try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }

    func pending() async -> [PendingNotification] {
        await UNUserNotificationCenter.current().pendingNotificationRequests().map { request in
            var due: Date?
            if let trigger = request.trigger as? UNCalendarNotificationTrigger { due = trigger.nextTriggerDate() }
            if let trigger = request.trigger as? UNTimeIntervalNotificationTrigger { due = trigger.nextTriggerDate() }
            return PendingNotification(id: request.identifier, title: request.content.title, due: due)
        }
    }

    func cancel(id: String) async -> Bool {
        let center = UNUserNotificationCenter.current()
        guard await center.pendingNotificationRequests().contains(where: { $0.identifier == id }) else { return false }
        center.removePendingNotificationRequests(withIdentifiers: [id])
        return true
    }

    func delivered() async -> [DeliveredNotification] {
        await UNUserNotificationCenter.current().deliveredNotifications().map {
            DeliveredNotification(id: $0.request.identifier, title: $0.request.content.title, at: $0.date)
        }
    }

    func standing() async -> NotificationStanding {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        var alerts = Self.word(settings.alertSetting)
        if settings.alertSetting == .enabled { alerts += " (\(Self.word(settings.alertStyle)))" }
        return NotificationStanding(
            authorization: Self.word(settings.authorizationStatus), alerts: alerts, sound: Self.word(settings.soundSetting),
            lockScreen: Self.word(settings.lockScreenSetting), notificationCenter: Self.word(settings.notificationCenterSetting),
            timeSensitive: Self.word(settings.timeSensitiveSetting), scheduledSummary: Self.word(settings.scheduledDeliverySetting),
            previews: Self.word(settings.showPreviewsSetting))
    }

    /// A setting iOS does not offer Topo (one it never asked for, like the badge) is `not available`.
    static func word(_ setting: UNNotificationSetting) -> String {
        switch setting {
        case .enabled: "on"
        case .disabled: "off"
        case .notSupported: "not available"
        @unknown default: "unknown"
        }
    }

    static func word(_ status: UNAuthorizationStatus) -> String {
        switch status {
        case .notDetermined: "never asked"
        case .denied: "denied"
        case .authorized: "allowed"
        case .provisional: "provisional (delivered quietly)"
        case .ephemeral: "ephemeral"
        @unknown default: "unknown"
        }
    }

    static func word(_ style: UNAlertStyle) -> String {
        switch style {
        case .none: "no banner"
        case .banner: "banners that leave by themselves"
        case .alert: "banners that stay"
        @unknown default: "unknown"
        }
    }

    static func word(_ previews: UNShowPreviewsSetting) -> String {
        switch previews {
        case .always: "always"
        case .whenAuthenticated: "when unlocked"
        case .never: "never"
        @unknown default: "unknown"
        }
    }
}
