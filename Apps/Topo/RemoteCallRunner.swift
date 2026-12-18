@preconcurrency import CloudKit
import Foundation
import TopoCore
import TopoTools
import UIKit

/// The phone's end of a call a hub's mind asks of it (`RemoteCall`, `topo --device iphone …` on
/// the Mac): something says the slot may hold a call (`check(via:)`: a push, the app coming to
/// the front, the wait for a hub's reply), the call is claimed and run through the tools the
/// guest's own `topo` reaches, less the ones a call from another device may not have
/// (`allowed`), and the answer is written back with how the phone came to run it.
///
/// It runs only under a login: the phase says signed in (`follow(signedIn:)`), the login's end has
/// not run (`LoginLife.standing`), and the mark taken before the slot is read is still current
/// when the call is claimed, which is judged before the tool runs and again after it. A call
/// claimed as the login ends is answered as a refusal and runs nothing; an answer whose login
/// ended while the tool ran is a refusal too, not the tool's words. The tool is handed the mark
/// as its call's login (`ToolCall.context`), as a call from the guest's `topo` is.
@MainActor
final class RemoteCallRunner {
    static let shared = RemoteCallRunner()

    /// The login the calls run under, and the device whose slot is read: the app's own, and a
    /// suite's.
    private let login: LoginLife
    private let device: DeviceID

    init(login: LoginLife = .shared, device: DeviceID = DeviceIdentity.current) {
        self.login = login
        self.device = device
    }

    /// The tools a hub may ask for. Not `github` or `secret`, whose answers are tokens and would
    /// rest in a synced record; not `files`, `screen`, `open-url` or `photos`, which need the
    /// person at the screen or write into the guest's home; not `context`, which is this
    /// device's own conversation; not `control`, whose `request` sends a secret the phone keeps to
    /// any host at a press of the lock screen, and whose `secret set` would carry a token in the
    /// synced call. `home` refuses a lock's and a door's target, as a widget's does.
    static let allowed: Set<String> = ["timer", "notify", "reminders", "calendar", "contacts", "location", "maps",
                                       "home", "activity", "widget", "look", "voice", "log", "perf"]

    private var table: ToolTable?
    private var database: (any RecordDatabase)?
    private var signedIn = false
    private var checking = false
    private var again: String?
    private var watching: Task<Void, Never>?
    /// The tool a claimed call is running, by whatever said the slot held it: cancelled when the
    /// login ends, so a tool waiting on the person (a permission's prompt) does nothing after it.
    private var running: Task<ToolReply, Never>?

    func install(tools: [any Tool], database: any RecordDatabase) {
        table = WidgetActions.table(tools.filter { Self.allowed.contains($0.name) })
        self.database = database
        // A login's end stops the watch at once; `underLogin` reads the same end for the calls.
        login.onEnd { [weak self] in self?.stop() }
    }

    func follow(signedIn: Bool) {
        self.signedIn = signedIn
        if !signedIn { stop() }
    }

    /// The login is over: the watch stops and the tool a call is running is cancelled.
    private func stop() {
        watching?.cancel()
        running?.cancel()
    }

    /// Runs a claimed call's tool as a task a login's end can cancel.
    private func run(_ argv: [String], table: ToolTable, under epoch: LoginLife.Epoch) async -> ToolReply {
        let work = Task {
            await ToolCall.$context.withValue(epoch) {
                await ToolService.bounded(argv, table: table, until: .now + ToolService.defaultBound,
                                          bound: ToolService.defaultBound)
            }
        }
        running = work
        // The login ended between the claim's check and this line: the task starts cancelled.
        if !underLogin || !epoch.isCurrent { work.cancel() }
        let reply = await work.value
        if running == work { running = nil }
        return reply
    }

    /// Whether a call may run now: signed in by the phase, and no login's end has run since.
    private var underLogin: Bool { signedIn && login.standing }

    /// Reads the slot and runs what it holds. One check at a time; one asked for meanwhile runs
    /// after it, since the call it is for may have been written since the read.
    func check(via: String) async {
        guard underLogin, let table, let database else { return }
        if checking { again = via; return }
        checking = true
        defer { checking = false }
        var via = via
        while true {
            let epoch = login.epoch
            let state = UIApplication.shared.applicationState
            let how = "via=\(via) app=\(state == .active ? "active" : state == .background ? "background" : "inactive")"
            let ran = await RemoteCalls.serve(device, in: database.answering(within: 8), evidence: { call in
                "\(how) claimed=\(Int(Date().timeIntervalSince(call.askedAt) * 1000))ms"
            }, run: { argv in
                // The slot's read and the claim were awaited: a sign-out since runs nothing.
                guard await self.underLogin, await epoch.isCurrent else {
                    return (Int64(ToolReply.refused), "topo: signed out on that device\n")
                }
                Perf.mark("remote.call \(argv.first ?? "")")
                let reply = await self.run(argv, table: table, under: epoch)
                guard await epoch.isCurrent else { return (Int64(ToolReply.refused), "topo: signed out on that device while the call ran\n") }
                return (Int64(reply.status), reply.text)
            })
            if ran != nil { Perf.mark("remote.call.done \(how)") }
            guard underLogin, let next = again else { again = nil; return }
            again = nil
            via = next
        }
    }

    /// While a hub is answering a turn this phone sent and Topo is in front, the slot is read
    /// every second and a half: the mind's call arrives mid-turn, and a push is the system's to
    /// deliver when it likes.
    func watch(while waiting: @escaping @MainActor () -> Bool) {
        watching?.cancel()
        watching = Task { [weak self] in
            while !Task.isCancelled, waiting() {
                try? await Task.sleep(for: .milliseconds(1500))
                guard !Task.isCancelled, waiting() else { return }
                await self?.check(via: "turn")
            }
        }
    }
}

/// The push that says a hub wrote a call into a device's slot: silent, as `TurnPush`.
enum CallPush {
    static let subscriptionID = "tool-call-moved"

    static func subscription() -> CKQuerySubscription {
        let subscription = CKQuerySubscription(
            recordType: RemoteCall.recordType, predicate: NSPredicate(format: "sequence > 0"),
            subscriptionID: subscriptionID, options: [.firesOnRecordCreation, .firesOnRecordUpdate])
        subscription.zoneID = TopoCloudKit.zoneID
        let info = CKSubscription.NotificationInfo()
        info.shouldSendContentAvailable = true
        subscription.notificationInfo = info
        return subscription
    }
}

/// The push that shows a hub's words (`RemoteAlert`): an alert the system draws from the record's
/// `title` and `body`, with no code of Topo's run to show it, and `content-available` beside it,
/// so a phone it does wake reads its slot too. Unlike every other push of Topo's, it carries words.
enum AlertPush {
    static let subscriptionID = "alert-said"

    static func subscription() -> CKQuerySubscription {
        let subscription = CKQuerySubscription(
            recordType: RemoteAlert.recordType, predicate: NSPredicate(format: "sequence > 0"),
            subscriptionID: subscriptionID, options: [.firesOnRecordCreation, .firesOnRecordUpdate])
        subscription.zoneID = TopoCloudKit.zoneID
        let info = CKSubscription.NotificationInfo()
        // No such key is in the app's strings, so each key is its own format: the field's value.
        info.titleLocalizationKey = "%1$@"
        info.titleLocalizationArgs = ["title"]
        info.alertLocalizationKey = "%1$@"
        info.alertLocalizationArgs = ["body"]
        info.soundName = "default"
        info.shouldSendContentAvailable = true
        subscription.notificationInfo = info
        return subscription
    }
}

/// A notice the hub sent (`Notice`): an alert the system draws from the record's `title` and `body`
/// in the notices' category, carrying the three desired keys its buttons are read from
/// (`NoticeButtons.read(pushFields:)`), with no code of Topo's run to show it. It wakes nothing:
/// a tap is handed to the app as any notice's is.
enum NoticePush {
    static let subscriptionID = NoticeButtons.hubSubscription

    static func subscription() -> CKQuerySubscription {
        let subscription = CKQuerySubscription(
            recordType: Notice.recordType, predicate: NSPredicate(format: "sequence > 0"),
            subscriptionID: subscriptionID, options: [.firesOnRecordCreation])
        subscription.zoneID = TopoCloudKit.zoneID
        let info = CKSubscription.NotificationInfo()
        info.titleLocalizationKey = "%1$@"
        info.titleLocalizationArgs = ["title"]
        info.alertLocalizationKey = "%1$@"
        info.alertLocalizationArgs = ["body"]
        info.soundName = "default"
        info.category = NoticeButtons.category
        info.desiredKeys = NoticeButtons.pushKeys
        subscription.notificationInfo = info
        return subscription
    }
}

/// A reply the hub's mind saved, shown by the system as an alert on every device of the Apple ID
/// that has Topo away from the front; with Topo in front the reply is on the screen and the
/// alert is not presented (`TopoAppDelegate`'s `willPresent`).
enum ReplyPush {
    static let subscriptionID = "reply-said"

    static func subscription() -> CKQuerySubscription {
        let subscription = CKQuerySubscription(
            recordType: RemoteAlert.Kind.reply.recordType, predicate: NSPredicate(format: "sequence > 0"),
            subscriptionID: subscriptionID, options: [.firesOnRecordCreation, .firesOnRecordUpdate])
        subscription.zoneID = TopoCloudKit.zoneID
        let info = CKSubscription.NotificationInfo()
        info.titleLocalizationKey = "%1$@"
        info.titleLocalizationArgs = ["title"]
        info.alertLocalizationKey = "%1$@"
        info.alertLocalizationArgs = ["body"]
        info.soundName = "default"
        subscription.notificationInfo = info
        return subscription
    }

    /// Whether a notification about to be presented is a reply's.
    static func isReply(_ userInfo: [AnyHashable: Any]) -> Bool {
        CKNotification(fromRemoteNotificationDictionary: userInfo)?.subscriptionID == subscriptionID
    }
}

enum RemotePushes {
    /// Registers the subscriptions unless this Apple ID has them. A failure costs the pushes only.
    /// A save is judged by its own result for the id: the call throws only for the whole request,
    /// and a subscription the server refused is in its per-item result (as `HubPush`).
    static func ensureSubscriptions() async {
        guard await AppRecords.isCloudKit() else { return }
        let database = CKContainer(identifier: TopoCloudKit.containerIdentifier).privateCloudDatabase
        for (id, make) in [(CallPush.subscriptionID, CallPush.subscription), (AlertPush.subscriptionID, AlertPush.subscription),
                           (ReplyPush.subscriptionID, ReplyPush.subscription), (NoticePush.subscriptionID, NoticePush.subscription)] {
            do {
                _ = try await database.subscription(for: id)
            } catch let error as CKError where error.code == .unknownItem {
                do {
                    let (saved, _) = try await database.modifySubscriptions(saving: [make()], deleting: [])
                    guard let result = saved[id] else {
                        Perf.mark("remote.subscribe.failed \(id) unanswered")
                        continue
                    }
                    _ = try result.get()
                    Perf.mark("remote.subscribed \(id)")
                } catch {
                    Perf.mark("remote.subscribe.failed \(id) \((error as? CKError)?.code.rawValue ?? -1)")
                }
            } catch {}
        }
    }

    /// Which of the two a push is, or nil for anybody else's.
    static func kind(_ userInfo: [AnyHashable: Any]) -> String? {
        guard let notification = CKNotification(fromRemoteNotificationDictionary: userInfo) else { return nil }
        switch notification.subscriptionID {
        case CallPush.subscriptionID: return "push"
        case AlertPush.subscriptionID: return "alert"
        default: return nil
        }
    }
}
