import Contacts
import CoreLocation
import EventKit
import Foundation
import os
import TopoCore
import TopoTools
import UserNotifications
import XCTest

@testable import Topo

/// A permission standing where the test puts it, counting its prompts.
private final class Permission: Authorizer, @unchecked Sendable {
    let name: String
    private let lock = NSLock()
    private var standing: Access
    private let answer: Bool
    private var _prompts = 0

    init(_ name: String = "Reminders", _ standing: Access = .granted, answer: Bool = true) {
        self.name = name
        self.standing = standing
        self.answer = answer
    }

    var prompts: Int { lock.withLock { _prompts } }
    func access() async -> Access { lock.withLock { standing } }
    func request() async -> Bool {
        lock.withLock {
            _prompts += 1
            standing = answer ? .granted : .denied
        }
        return answer
    }
}

/// A permission never asked for, whose prompt stays up until the test answers it.
private final class HeldPrompt: Authorizer, @unchecked Sendable {
    let name = "Reminders"
    private let lock = NSLock()
    private var standing = Access.undetermined
    private var answer: CheckedContinuation<Bool, Never>?

    var isUp: Bool { lock.withLock { answer != nil } }
    func access() async -> Access { lock.withLock { standing } }
    func request() async -> Bool {
        await withCheckedContinuation { continuation in lock.withLock { answer = continuation } }
    }

    func allow() {
        let held = lock.withLock {
            standing = .granted
            defer { answer = nil }
            return answer
        }
        held?.resume(returning: true)
    }
}

private final class Reminders: ReminderStore, @unchecked Sendable {
    private let lock = NSLock()
    var records: [ReminderRecord] = []
    private var _touched = false
    var touched: Bool { lock.withLock { _touched } }

    func lists() async throws -> [CalendarRecord] {
        lock.withLock { _touched = true }
        return [CalendarRecord(id: "l1", title: "Home", account: "iCloud"), CalendarRecord(id: "l2", title: "Work", account: "iCloud")]
    }
    func reminders(list: String?, done: Bool) async throws -> [ReminderRecord] {
        lock.withLock {
            _touched = true
            return records.filter { $0.done == done && (list == nil || $0.list == list) }
        }
    }
    func add(title: String, list: String?, due: ToolDates.Reading?, notes: String?) async throws -> ReminderRecord {
        guard list == nil || ["Home", "Work"].contains(list!) else { throw ToolFailure("no list called \(list!)") }
        return lock.withLock {
            _touched = true
            let record = ReminderRecord(id: "r\(records.count + 1)", title: title, list: list ?? "Home", due: due, done: false, notes: notes)
            records.append(record)
            return record
        }
    }
    func complete(id: String) async throws -> ReminderRecord {
        try lock.withLock {
            guard let index = records.firstIndex(where: { $0.id == id }) else { throw ToolFailure("no reminder with the id \(id)") }
            records[index].done = true
            return records[index]
        }
    }
    var details: [String: ItemDetail] = [:]
    func reminder(id: String) async throws -> (reminder: ReminderRecord, detail: ItemDetail)? {
        lock.withLock {
            records.first { $0.id == id }.map { (reminder: $0, detail: details[id] ?? ItemDetail()) }
        }
    }
}

private final class Events: EventStore, @unchecked Sendable {
    private let lock = NSLock()
    var records: [EventRecord] = []
    var asked: (Date, Date)?

    /// Two accounts, each with a Work.
    let calendarRecords = [CalendarRecord(id: "k1", title: "Home", account: "iCloud"), CalendarRecord(id: "k2", title: "Work", account: "iCloud"),
                           CalendarRecord(id: "k3", title: "Work", account: "Google")]

    func calendars() async throws -> [CalendarRecord] { calendarRecords }
    func events(from: Date, to: Date, calendar: String?) async throws -> [EventRecord] {
        lock.withLock {
            asked = (from, to)
            return records.filter { $0.start < to && $0.end > from }
        }
    }
    func add(title: String, start: ToolDates.Reading, end: ToolDates.Reading, allDay: Bool, calendar: String?,
             location: String?, notes: String?) async throws -> EventRecord {
        let chosen = try calendar.map { try CalendarRecord.pick($0, from: calendarRecords, kind: "calendar") }
        return lock.withLock {
            let record = EventRecord(id: "e\(records.count + 1)", title: title, calendar: chosen?.qualified ?? "Home",
                                     start: start.date, end: end.date, allDay: allDay, location: location)
            records.append(record)
            return record
        }
    }
    var details: [String: ItemDetail] = [:]
    func event(id: String) async throws -> (event: EventRecord, detail: ItemDetail)? {
        lock.withLock {
            records.first { $0.id == id }.map { (event: $0, detail: details[id] ?? ItemDetail()) }
        }
    }
}

private typealias Scheduler = FakeNotificationScheduler

private struct Directory: ContactDirectory {
    let people = [
        ContactRecord(id: "c1", name: "Helen du Rose", phones: ["mobile +44 7700 900123"], emails: ["home helen@example.com"], birthday: "--03-14"),
        ContactRecord(id: "c2", name: "Krista", organization: "Somewhere"),
    ]
    func search(_ query: String) async throws -> [ContactRecord] { people.filter { $0.name.localizedCaseInsensitiveContains(query) } }
    func contact(id: String) async throws -> ContactRecord? { people.first { $0.id == id } }
    func groups() async throws -> [ContactGroup] {
        [ContactGroup(id: "g1", name: "Family", account: "iCloud"), ContactGroup(id: "g2", name: "Climbing", account: nil)]
    }
    func members(group id: String) async throws -> [ContactRecord]? {
        switch id {
        case "g1": people
        case "g2": []
        default: nil
        }
    }
}

private struct Place: Locator {
    let at: Date
    func fix() async throws -> LocationFix {
        LocationFix(latitude: 37.76, longitude: -122.42, accuracy: 12, at: at, precise: false, place: "Mission District, San Francisco")
    }
}

final class PhoneToolsTests: XCTestCase {
    private let noon = ISO8601DateFormatter().date(from: "2026-09-26T19:00:00Z")!

    // MARK: The bound

    /// A `work` still running at the bound is told it is no longer wanted: a geocode or a read
    /// that honours cancellation stops there rather than running on with its answer going nowhere.
    func testWorkStillRunningAtTheBoundIsCancelled() async {
        let stopped = expectation(description: "the work saw its cancellation")
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let reply: Int? = await PhoneTool.within(.milliseconds(50)) {
            try? await Task.sleep(for: .seconds(30))
            cancelled.withLock { $0 = Task.isCancelled }
            stopped.fulfill()
            return 1
        }
        XCTAssertNil(reply)
        await fulfillment(of: [stopped], timeout: 5)
        XCTAssertTrue(cancelled.withLock { $0 })
    }

    /// The other way round: work that answers at once lets the bound's sleep go too, rather than
    /// leaving it to run out its time. Seen through what a task holds: the bound's task carries the
    /// caller's task-locals, so an object bound there outlives the call only while that task runs.
    func testTheBoundsSleepIsCancelledWhenTheWorkAnswersAtOnce() async throws {
        let watched = Watched()
        let reply: Int? = await Watched.$held.withValue(watched.object) {
            await PhoneTool.within(.seconds(60)) { 1 }
        }
        XCTAssertEqual(reply, 1)
        watched.object = nil
        let deadline = ContinuousClock.now + .seconds(5)
        while watched.alive, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(watched.alive, "the bound's task still runs after the work answered")
    }

    // MARK: Permission first

    /// Review focus 12: a refusal says so, and never reaches the store as an empty answer.
    func testADeniedPermissionIsARefusalAndTheStoreIsNeverTouched() async {
        let store = Reminders()
        let tool = RemindersTool(store: store, authorizer: Permission("Reminders", .denied), broker: PermissionBroker())
        let reply = await tool.run([])
        XCTAssertEqual(reply.status, ToolReply.denied)
        XCTAssertTrue(reply.text.contains("not allowed to use Reminders"), reply.text)
        XCTAssertFalse(store.touched)
    }

    func testTheFirstCallAsksAndTheNextDoesNot() async {
        let permission = Permission("Reminders", .undetermined, answer: true)
        let tool = RemindersTool(store: Reminders(), authorizer: permission, broker: PermissionBroker())
        _ = await tool.run([])
        _ = await tool.run(["lists"])
        XCTAssertEqual(permission.prompts, 1)
        let refused = Permission("Contacts", .undetermined, answer: false)
        let contacts = ContactsTool(directory: Directory(), authorizer: refused, broker: PermissionBroker())
        let reply = await contacts.run(["search", "Helen"])
        XCTAssertEqual(reply.status, ToolReply.denied)
        XCTAssertEqual(refused.prompts, 1)
    }

    /// Codex on #214: a call no tool takes is refused before any prompt, so it never raises one.
    func testACallTheToolDoesNotTakeAsksNothing() async {
        let reminders = Permission("Reminders", .undetermined), calendars = Permission("Calendars", .undetermined)
        let notifications = Permission("Notifications", .undetermined), contacts = Permission("Contacts", .undetermined)
        let location = Permission("Location", .undetermined)
        let broker = PermissionBroker()
        let calls: [(any Tool, [String])] = [
            (RemindersTool(store: Reminders(), authorizer: reminders, broker: broker), ["delete", "r1"]),
            (RemindersTool(store: Reminders(), authorizer: reminders, broker: broker), ["add", "x", "--due", "tomorrow"]),
            (CalendarTool(store: Events(), authorizer: calendars, broker: broker), ["--from", "2026-09-28", "--to", "2026-09-27"]),
            (NotifyTool(scheduler: Scheduler(), authorizer: notifications, broker: broker), ["x", "--in", "soon"]),
            (ContactsTool(directory: Directory(), authorizer: contacts, broker: broker), ["delete", "all"]),
            (LocationTool(locator: Place(at: noon), authorizer: location, broker: broker), ["precise"]),
        ]
        for (tool, arguments) in calls {
            let reply = await tool.run(arguments)
            XCTAssertEqual(reply.status, ToolReply.usage, "\(tool.name) \(arguments): \(reply.text)")
        }
        XCTAssertEqual([reminders, calendars, notifications, contacts, location].map(\.prompts), [0, 0, 0, 0, 0])
    }

    /// Codex on #214: the service answers status 4 at its bound by cancelling the call. A prompt
    /// allowed after that stands for the next call, and this one adds nothing, so a retry never
    /// makes a second reminder.
    func testACallCancelledWhileItsPromptIsUpDoesNothingWhenThePersonAllows() async throws {
        let store = Reminders()
        let prompt = HeldPrompt()
        let tool = RemindersTool(store: store, authorizer: prompt, broker: PermissionBroker())
        let call = Task { await tool.run(["add", "Milk"]) }
        for _ in 0..<500 where !prompt.isUp { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(prompt.isUp)
        call.cancel()
        prompt.allow()
        let reply = await call.value
        XCTAssertEqual(reply.status, ToolReply.timedOut, reply.text)
        XCTAssertTrue(store.records.isEmpty)
        let retry = await tool.run(["add", "Milk"])
        XCTAssertEqual(retry.status, ToolReply.ok, retry.text)
        XCTAssertEqual(store.records.map(\.title), ["Milk"])
    }

    // MARK: Confined

    func testConfinedWorkRunsOnItsOwnQueue() async throws {
        let confined = Confined("the store", label: "test.confined")
        let key = DispatchSpecificKey<Int>()
        confined.queue.setSpecific(key: key, value: 1)
        let seen = try await confined.run { value, _ in (value, DispatchQueue.getSpecific(key: key)) }
        XCTAssertEqual(seen.0, "the store")
        XCTAssertEqual(seen.1, 1)
    }

    /// A call cancelled at the bound before the queue reached it never runs.
    func testConfinedWorkCancelledBeforeTheQueueReachesItNeverRuns() async throws {
        let confined = Confined((), label: "test.confined")
        let hold = DispatchSemaphore(value: 0)
        confined.queue.async { hold.wait() }
        let ran = OSAllocatedUnfairLock(initialState: false)
        let call = Task { try await confined.run { _, _ in ran.withLock { $0 = true } } }
        try await Task.sleep(for: .milliseconds(50))
        call.cancel()
        hold.signal()
        do {
            try await call.value
            XCTFail("a cancelled call ran")
        } catch is CancellationError {}
        XCTAssertFalse(ran.withLock { $0 })
    }

    /// A call cancelled while its work was under way stops at the check before it saves.
    func testConfinedWorkCancelledWhileItRunsSavesNothing() async throws {
        let confined = Confined((), label: "test.confined")
        let started = OSAllocatedUnfairLock(initialState: false), saved = OSAllocatedUnfairLock(initialState: false)
        let proceed = DispatchSemaphore(value: 0)
        let call = Task {
            try await confined.run { _, cancellation in
                started.withLock { $0 = true }
                proceed.wait()
                try cancellation.check()
                saved.withLock { $0 = true }
            }
        }
        for _ in 0..<500 where !started.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(10)) }
        call.cancel()
        proceed.signal()
        do {
            try await call.value
            XCTFail("a cancelled call saved")
        } catch is CancellationError {}
        XCTAssertFalse(saved.withLock { $0 })
    }

    // MARK: Reminders

    func testRemindersAddListAndMarkDone() async {
        let store = Reminders()
        let tool = RemindersTool(store: store, authorizer: Permission(), broker: PermissionBroker())
        let added = await tool.run(["add", "Buy oat milk", "--list", "Home", "--due", "2026-09-27", "--notes", "the barista one"])
        XCTAssertEqual(added.status, ToolReply.ok, added.text)
        XCTAssertEqual(added.text, "added: r1 | Buy oat milk | Home | due 2026-09-27 | notes: the barista one\n")
        _ = await tool.run(["add", "Call Helen", "--due", "2026-09-26T18:00"])
        let listed = await tool.run([])
        XCTAssertEqual(listed.text.split(separator: "\n").first.map(String.init), "r2 | Call Helen | Home | due \(ToolDates.write(ToolDates.read("2026-09-26T18:00")!.date))")
        let before = await tool.run(["--due-before", "2026-09-27"])
        XCTAssertFalse(before.text.contains("oat milk"))
        let done = await tool.run(["done", "r1"])
        XCTAssertEqual(done.status, ToolReply.ok)
        XCTAssertTrue(done.text.hasSuffix("| done | notes: the barista one\n"), done.text)
        let reply1 = await tool.run([])
        XCTAssertFalse(reply1.text.contains("oat milk"))
        let reply2 = await tool.run(["--done"])
        XCTAssertTrue(reply2.text.contains("oat milk"))
    }

    /// #245: the call with nothing after it leaves out the reminders with no due date and counts
    /// them on a last line; `--all` is the whole listing, and naming a part is answered whole.
    func testRemindersWithNothingAfterItLeavesOutTheUndatedAndCountsThem() async {
        let store = Reminders()
        let tool = RemindersTool(store: store, authorizer: Permission(), broker: PermissionBroker())
        let late = ToolDates.read("2026-09-28")!, soon = ToolDates.read("2026-09-26T18:00")!
        store.records = [ReminderRecord(id: "d1", title: "Later", list: "Home", due: late, done: false, notes: nil),
                         ReminderRecord(id: "d2", title: "Sooner", list: "Work", due: soon, done: false, notes: "bring the form")]
            + (1...222).map { ReminderRecord(id: "u\($0)", title: "Backlog \($0)", list: $0 % 2 == 0 ? "Home" : "Work", due: nil, done: false,
                                              notes: String(repeating: "a long note ", count: 25)) }
            + [ReminderRecord(id: "x1", title: "Finished", list: "Home", due: nil, done: true, notes: nil)]
        let dated = "d2 | Sooner | Work | due \(ToolDates.write(soon.date)) | notes: bring the form\nd1 | Later | Home | due 2026-09-28\n"

        let bare = await tool.run([])
        XCTAssertEqual(bare.status, ToolReply.ok, bare.text)
        XCTAssertEqual(bare.text, dated + "and 222 with no due date — topo reminders --all lists them\n")
        let named = await tool.run(["list"])
        XCTAssertEqual(named.text, bare.text)

        let all = await tool.run(["--all"])
        let lines = all.text.split(separator: "\n")
        XCTAssertEqual(lines.count, 224)
        XCTAssertTrue(all.text.hasPrefix(dated + "u1 | Backlog 1 | Work | no due date | notes: a long note"), String(all.text.prefix(300)))
        XCTAssertFalse(all.text.contains("topo reminders --all"))
        XCTAssertGreaterThan(all.text.utf8.count, 60_000)
        XCTAssertLessThan(bare.text.utf8.count, 300)

        // A named list is the caller saying which part: whole, the undated included.
        let home = await tool.run(["--list", "Home"])
        XCTAssertEqual(home.text.split(separator: "\n").count, 112)
        XCTAssertFalse(home.text.contains("topo reminders --all"))
        let done = await tool.run(["--done"])
        XCTAssertEqual(done.text, "x1 | Finished | Home | no due date | done\n")
        let before = await tool.run(["--due-before", "2026-09-27"])
        XCTAssertEqual(before.text, "d2 | Sooner | Work | due \(ToolDates.write(soon.date)) | notes: bring the form\n")

        // Nothing undated: the dated lines and no counting line.
        let undatedRecords = store.records.filter { $0.due == nil }
        store.records.removeAll { $0.due == nil }
        let datedOnly = await tool.run([])
        XCTAssertEqual(datedOnly.text, dated)
        store.records += undatedRecords

        // Nothing dated: the count alone. Nothing at all: as before.
        store.records.removeAll { $0.due != nil }
        let undated = await tool.run([])
        XCTAssertEqual(undated.text, "222 with no due date — topo reminders --all lists them\n")
        store.records = []
        let none = await tool.run([])
        XCTAssertEqual(none.text, "no reminders\n")
        XCTAssertEqual(try tool.parse([]), .reminders(list: nil, before: nil, done: false, undated: false))
        XCTAssertEqual(try tool.parse(["--all"]), .reminders(list: nil, before: nil, done: false, undated: true))
        let refused = await tool.run(["add", "Milk", "--all"])
        XCTAssertEqual(refused.status, ToolReply.usage, refused.text)
    }

    /// #245: the call with nothing after it is at most 24 KB however many reminders are due: the
    /// soonest whole, then how many later ones were left out, then how many have no due date.
    func testRemindersWithNothingAfterItIsAtMostTwentyFourKilobytes() async {
        let store = Reminders()
        let tool = RemindersTool(store: store, authorizer: Permission(), broker: PermissionBroker())
        let first = ToolDates.read("2026-09-26")!.date
        store.records = (0..<400).map {
            ReminderRecord(id: "d\($0)", title: "Due \($0)", list: "Home", due: ToolDates.Reading(date: first.addingTimeInterval(Double($0) * 86400), hasTime: false),
                           done: false, notes: String(repeating: "é", count: 150))
        } + (0..<5).map { ReminderRecord(id: "u\($0)", title: "Someday \($0)", list: "Home", due: nil, done: false, notes: nil) }
        let bare = await tool.run([])
        XCTAssertLessThanOrEqual(bare.text.utf8.count, RemindersTool.budget)
        XCTAssertTrue(bare.text.hasSuffix("\n"))
        let lines = bare.text.split(separator: "\n").map(String.init)
        let kept = lines.count - 2
        XCTAssertGreaterThan(kept, 50)
        XCTAssertLessThan(kept, 400)
        XCTAssertTrue(lines[0].hasPrefix("d0 | Due 0 | Home | due 2026-09-26 | notes: "), lines[0])
        XCTAssertTrue(lines[kept - 1].hasPrefix("d\(kept - 1) | Due \(kept - 1) | "), lines[kept - 1])
        XCTAssertEqual(lines[kept], "… \(400 - kept) more due later, cut at 24 KB — topo reminders --due-before DATE lists the ones due before a day")
        XCTAssertEqual(lines[kept + 1], "and 5 with no due date — topo reminders --all lists them")
        XCTAssertLessThanOrEqual((lines[kept] + "\n" + lines[kept + 1] + "\n").utf8.count, RemindersTool.countingRoom)
        // One more line would not have fitted.
        let size = lines[0].utf8.count + 1
        XCTAssertGreaterThan(kept * size + size, RemindersTool.budget - RemindersTool.countingRoom)
        // The whole listing is not cut.
        let all = await tool.run(["--all"])
        XCTAssertEqual(all.text.split(separator: "\n").count, 405)
        XCTAssertFalse(all.text.contains("…"))
    }

    /// The inbox keeps a hash of each line, so a watched line may change only when its item does.
    /// Mutant: a moment written in the device's zone, which a change of zone tells again as news.
    func testAWatchedLineIsWrittenTheSameInAnyTimeZone() async {
        let moment = Date(timeIntervalSince1970: 1_790_000_000)   // 2026-09-21T14:13:20Z
        let event = EventRecord(id: "e1", title: "Dentist", calendar: "Home (iCloud)", start: moment, end: moment.addingTimeInterval(3600),
                                allDay: false, location: "Valencia St")
        XCTAssertEqual(CalendarTool.watched(event), "e1 | Dentist | 2026-09-21T14:13:20Z to 2026-09-21T15:13:20Z | Home (iCloud)")
        let zoned = ReminderRecord(id: "r1", title: "Call", list: "Home", due: ToolDates.Reading(date: moment, hasTime: true), done: false, notes: "long notes")
        XCTAssertEqual(RemindersTool.watched(zoned), "r1 | Call | Home | due 2026-09-21T14:13:20Z")
        var held = zoned
        held.dueHeld = "2026-09-21T09:00"
        XCTAssertEqual(RemindersTool.watched(held), "r1 | Call | Home | due 2026-09-21T09:00")
        // An all-day event's days are the device's own, which is what EventKit hands a day in.
        let day = Calendar.current.startOfDay(for: moment)
        let visit = EventRecord(id: "e2", title: "Helen visits", calendar: "Home", start: day, end: day.addingTimeInterval(2 * 86400), allDay: true, location: nil)
        XCTAssertEqual(CalendarTool.watched(visit), "e2 | Helen visits | all day \(ToolDates.day(day)) to \(ToolDates.day(day.addingTimeInterval(86400 + 3600))) | Home")
        XCTAssertEqual(RemindersTool.watched(ReminderRecord(id: "r2", title: "Someday", list: "Home", due: nil, done: false, notes: nil)),
                       "r2 | Someday | Home | no due date")

        // What the reminder holds: its own day and minute where it names no zone, the moment where it does.
        var floating = DateComponents(year: 2026, month: 9, day: 21, hour: 9, minute: 5)
        XCTAssertEqual(EventKitStore.held(floating, at: moment), "2026-09-21T09:05")
        XCTAssertEqual(EventKitStore.held(DateComponents(year: 2026, month: 9, day: 21), at: moment), "2026-09-21")
        floating.timeZone = TimeZone(identifier: "America/Los_Angeles")
        XCTAssertEqual(EventKitStore.held(floating, at: moment), "2026-09-21T14:13:20Z")
    }

    /// Codex on #837: the cut falls after the same reminders wherever the device is, so the order
    /// is by what each line says. A reminder with no time zone is a different moment in each zone
    /// (its `due.date` here is one zone's reading of it); its written due date is not.
    /// Mutant: the listing ordered by `due.date`, which puts the floating one first in one zone and last in another.
    func testTheWatchedOrderDoesNotMoveWithTheTimeZone() async {
        let store = Reminders()
        let tool = RemindersTool(store: store, authorizer: Permission("Reminders"), broker: PermissionBroker())
        let noonUTC = ISO8601DateFormatter().date(from: "2026-09-21T12:00:00Z")!
        var orders: [String] = []
        // 09:00 with no zone, read in Los Angeles (16:00Z) and then in UTC (09:00Z).
        for reading in ["2026-09-21T16:00:00Z", "2026-09-21T09:00:00Z"] {
            let moment = ISO8601DateFormatter().date(from: reading)!
            store.records = [
                ReminderRecord(id: "floating", title: "A", list: "Home", due: ToolDates.Reading(date: moment, hasTime: true), done: false, notes: nil,
                               dueHeld: "2026-09-21T09:00"),
                ReminderRecord(id: "zoned", title: "B", list: "Home", due: ToolDates.Reading(date: noonUTC, hasTime: true), done: false, notes: nil,
                               dueHeld: "2026-09-21T12:00:00Z"),
                ReminderRecord(id: "undated", title: "C", list: "Home", due: nil, done: false, notes: nil),
            ]
            orders.append((await tool.run(["--watch"])).text)
        }
        XCTAssertEqual(orders[0], "floating | A | Home | due 2026-09-21T09:00\nzoned | B | Home | due 2026-09-21T12:00:00Z\nundated | C | Home | no due date\n")
        XCTAssertEqual(orders[1], orders[0])
    }

    /// Codex on #837: the calendar's watched lines are ordered by what each says, so an all-day
    /// event and a timed one keep their places whichever zone the device is in, and two at one
    /// moment are ordered by id, not title. The events come shuffled; an all-day event's start is
    /// the device's midnight, as EventKit hands it.
    /// Mutants: no sort; the listing's own order by start and title.
    func testTheCalendarsWatchedOrderIsByTheLinesInAnyZone() async throws {
        let events = Events()
        let moment = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-21T12:00:00Z"))
        let early = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-21T03:00:00Z"))
        let tool = CalendarTool(store: events, authorizer: Permission("Calendars"), broker: PermissionBroker(), now: { early - 3600 })
        let zone = NSTimeZone.default
        defer { NSTimeZone.default = zone }
        var orders: [[String]] = []
        // Tokyo's midnight of the 21st is before 03:00Z, Los Angeles's after it.
        for name in ["Asia/Tokyo", "America/Los_Angeles"] {
            NSTimeZone.default = try XCTUnwrap(TimeZone(identifier: name))
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = NSTimeZone.default
            let midnight = calendar.startOfDay(for: moment)
            events.records = [
                EventRecord(id: "late-b", title: "Alpha", calendar: "Home", start: moment, end: moment + 600, allDay: false, location: nil),
                EventRecord(id: "early", title: "Early", calendar: "Home", start: early, end: early + 600, allDay: false, location: nil),
                EventRecord(id: "day", title: "Visit", calendar: "Home", start: midnight, end: midnight + 86400, allDay: true, location: nil),
                EventRecord(id: "late-a", title: "Zed", calendar: "Home", start: moment, end: moment + 600, allDay: false, location: nil),
            ]
            let listed = await tool.run(["--watch"])
            orders.append(listed.text.split(separator: "\n").map { String($0.prefix { $0 != " " }) })
        }
        XCTAssertEqual(orders[0], ["day", "early", "late-a", "late-b"])
        XCTAssertEqual(orders[1], orders[0])
    }

    /// Mutant: the watched listing left as long as the reminders are, which the inbox ends and
    /// tells nothing for, at every run.
    func testAWatchedListingFitsWhatASourceMayPrint() async {
        let store = Reminders()
        store.records = (1...900).map {
            ReminderRecord(id: "u\($0)", title: String(repeating: "é", count: 300), list: "Home", due: nil, done: false,
                           notes: String(repeating: "n", count: 400))
        } + [ReminderRecord(id: "x1", title: "Finished", list: "Home", due: nil, done: true, notes: nil)]
        let tool = RemindersTool(store: store, authorizer: Permission("Reminders"), broker: PermissionBroker())
        XCTAssertEqual(try tool.parse(["--watch", "--list", "Home"]), .watch(list: "Home"))
        XCTAssertThrowsError(try tool.parse(["--watch", "--done"]))
        let reply = await tool.run(["--watch"])
        XCTAssertEqual(reply.status, ToolReply.ok, reply.text)
        XCTAssertLessThanOrEqual(reply.text.utf8.count, WatchListing.budget)
        let lines = reply.text.split(separator: "\n")
        XCTAssertTrue(lines.allSatisfy { $0.count <= 600 })
        XCTAssertTrue(lines.last?.hasPrefix("more reminders than a source may print") ?? false, String(lines.last ?? ""))
        XCTAssertFalse(reply.text.contains("nnnn") || reply.text.contains("Finished"))
        // Reminders are kept, each title cut to its 120 characters. Mutant: only the last line printed.
        XCTAssertGreaterThan(lines.count, 100)
        XCTAssertEqual(lines.first.map(String.init), "u1 | " + String(repeating: "é", count: 120) + " | Home | no due date")
        // The same list printed again is the same lines.
        let again = await tool.run(["--watch"])
        XCTAssertEqual(again.text, reply.text)

        let events = Events()
        let now = noon
        let calendar = CalendarTool(store: events, authorizer: Permission("Calendars"), broker: PermissionBroker(), now: { now })
        let none = await calendar.run(["--watch"])
        events.records = (1...900).map {
            EventRecord(id: "e\($0)", title: String(repeating: "é", count: 300), calendar: "Home", start: now.addingTimeInterval(Double($0) * 60),
                        end: now.addingTimeInterval(Double($0) * 60 + 600), allDay: false, location: String(repeating: "l", count: 400))
        }
        let many = await calendar.run(["--watch"])
        let rows = many.text.split(separator: "\n")
        XCTAssertLessThanOrEqual(many.text.utf8.count, WatchListing.budget)
        XCTAssertGreaterThan(rows.count, 100)
        XCTAssertTrue(rows.first?.hasPrefix("e1 | " + String(repeating: "é", count: 120) + " | 2026-09-26T19:01:00Z to ") ?? false, String(rows.first ?? ""))
        XCTAssertTrue(rows.last?.hasPrefix("more events than a source may print") ?? false)
        XCTAssertFalse(many.text.contains("llll"))
        XCTAssertEqual(none.text, "no events\n")
        XCTAssertEqual(events.asked?.1, noon.addingTimeInterval(7 * 86400))
    }

    func testRemindersRefuseWhatTheyDoNotTake() async {
        let tool = RemindersTool(store: Reminders(), authorizer: Permission(), broker: PermissionBroker())
        for arguments in [["add"], ["add", "a", "b"], ["done"], ["delete", "r1"], ["--colour", "red"], ["add", "x", "--due", "tomorrow"]] {
            let reply = await tool.run(arguments)
            XCTAssertEqual(reply.status, ToolReply.usage, "\(arguments): \(reply.text)")
        }
        let missing = await tool.run(["done", "r9"])
        XCTAssertEqual(missing.status, ToolReply.failed)
        XCTAssertEqual(missing.text, "topo: no reminder with the id r9\n")
        let list = await tool.run(["add", "x", "--list", "Nowhere"])
        XCTAssertEqual(list.status, ToolReply.failed)
    }

    /// Codex on #214: `--notes --done` is `--notes` missing its value, not a note reading "--done".
    func testAnOptionIsNeverTheValueOfTheOneBeforeIt() async {
        let store = Reminders()
        let tool = RemindersTool(store: store, authorizer: Permission(), broker: PermissionBroker())
        let reply = await tool.run(["add", "Milk", "--notes", "--done"])
        XCTAssertEqual(reply.status, ToolReply.usage, reply.text)
        XCTAssertTrue(reply.text.hasPrefix("topo: --notes needs a value\n"), reply.text)
        XCTAssertFalse(store.touched)
    }

    /// Codex on #214: an option one form takes is refused by the others, not ignored.
    func testAnOptionForAnotherFormIsRefusedNotIgnored() async {
        let store = Reminders()
        let reminders = RemindersTool(store: store, authorizer: Permission(), broker: PermissionBroker())
        for arguments in [["add", "Milk", "--due-before", "2026-09-28"], ["add", "Milk", "--done"], ["--due", "2026-09-28"],
                          ["--notes", "x"], ["lists", "--list", "Home"], ["done", "r1", "--notes", "x"], ["list", "extra"]] {
            let reply = await reminders.run(arguments)
            XCTAssertEqual(reply.status, ToolReply.usage, "\(arguments): \(reply.text)")
        }
        XCTAssertFalse(store.touched)
        let refused = await reminders.run(["add", "Milk", "--due-before", "2026-09-28"])
        XCTAssertTrue(refused.text.hasPrefix("topo: reminders add takes no --due-before\n"), refused.text)

        let events = Events()
        let calendar = CalendarTool(store: events, authorizer: Permission("Calendars"), broker: PermissionBroker())
        for arguments in [["--start", "2026-09-28"], ["--all-day"], ["calendars", "--from", "2026-09-28"],
                          ["add", "x", "--start", "2026-09-28", "--end", "2026-09-28", "--from", "2026-09-28"]] {
            let reply = await calendar.run(arguments)
            XCTAssertEqual(reply.status, ToolReply.usage, "\(arguments): \(reply.text)")
        }
        XCTAssertNil(events.asked)
        XCTAssertTrue(events.records.isEmpty)

        let scheduler = Scheduler()
        let notify = NotifyTool(scheduler: scheduler, authorizer: Permission("Notifications"), broker: PermissionBroker())
        for arguments in [["list", "--in", "5m"], ["cancel", "topo-abc", "--at", "2026-09-28T10:00"]] {
            let reply = await notify.run(arguments)
            XCTAssertEqual(reply.status, ToolReply.usage, "\(arguments): \(reply.text)")
        }
    }

    // MARK: Calendar

    func testCalendarDefaultsToTheWeekAheadAndAdds() async {
        let store = Events()
        let now = noon
        let tool = CalendarTool(store: store, authorizer: Permission("Calendars"), broker: PermissionBroker(), now: { now })
        let reply3 = await tool.run([])
        XCTAssertEqual(reply3.text, "no events\n")
        XCTAssertEqual(store.asked?.0, now)
        XCTAssertEqual(store.asked?.1, now.addingTimeInterval(7 * 86400))
        let added = await tool.run(["add", "Dentist", "--start", "2026-09-28T09:00", "--end", "2026-09-28T10:00", "--location", "Valencia St"])
        XCTAssertEqual(added.status, ToolReply.ok, added.text)
        XCTAssertTrue(added.text.hasPrefix("added: e1 | Dentist | "), added.text)
        XCTAssertTrue(added.text.hasSuffix("| Home | at Valencia St\n"), added.text)
        let days = await tool.run(["add", "Helen visits", "--start", "2026-09-29", "--end", "2026-09-30"])
        XCTAssertTrue(days.text.hasPrefix("added: e2 | Helen visits | all day 2026-09-29 to 2026-09-30 | "), days.text)
        XCTAssertTrue(store.records[1].allDay)
        let listed = await tool.run(["--from", "2026-09-28", "--to", "2026-10-01"])
        XCTAssertEqual(listed.text.split(separator: "\n").count, 2)
    }

    func testCalendarRefusesABackwardsOrEndlessSpan() async {
        let store = Events()
        let tool = CalendarTool(store: store, authorizer: Permission("Calendars"), broker: PermissionBroker())
        for arguments in [["--from", "2026-09-28", "--to", "2026-09-27"], ["--from", "2026-01-01", "--to", "2028-01-01"],
                          ["add", "x", "--start", "2026-09-28T10:00"], ["add", "x", "--start", "2026-09-28T10:00", "--end", "2026-09-28T09:00"],
                          ["add", "x", "--start", "2026-09-30", "--end", "2026-09-29"],
                          ["add", "x", "--all-day", "--start", "2026-09-30T09:00", "--end", "2026-09-29T23:00"]] {
            let reply = await tool.run(arguments)
            XCTAssertEqual(reply.status, ToolReply.usage, "\(arguments)")
        }
        XCTAssertTrue(store.records.isEmpty)
    }

    /// Codex on #214: the most is a calendar year, not 366 days. 2026 is not a leap year, so 366
    /// days from its first day is a day past a year.
    func testCalendarsLongestSpanIsACalendarYear() async {
        let store = Events()
        let tool = CalendarTool(store: store, authorizer: Permission("Calendars"), broker: PermissionBroker())
        let over = await tool.run(["--from", "2026-01-01", "--to", "2027-01-02"])
        XCTAssertEqual(over.status, ToolReply.usage, over.text)
        XCTAssertNil(store.asked)
        let year = await tool.run(["--from", "2026-01-01", "--to", "2027-01-01"])
        XCTAssertEqual(year.status, ToolReply.ok, year.text)
        let leap = await tool.run(["--from", "2027-03-01", "--to", "2028-03-01"])
        XCTAssertEqual(leap.status, ToolReply.ok, leap.text)
    }

    /// Codex on #214: an all-day --end names the last day, so one day is --start and --end the
    /// same day, and the store is given midnight to the midnight after it — never a zero-length
    /// event said as ending the day before it starts.
    func testAnAllDayEventRunsThroughItsEndDay() async throws {
        let store = Events()
        let tool = CalendarTool(store: store, authorizer: Permission("Calendars"), broker: PermissionBroker())
        let one = await tool.run(["add", "Holiday", "--start", "2026-09-29", "--end", "2026-09-29"])
        XCTAssertEqual(one.status, ToolReply.ok, one.text)
        XCTAssertEqual(one.text, "added: e1 | Holiday | all day 2026-09-29 | Home\n")
        let record = try XCTUnwrap(store.records.first)
        let days = Calendar.current
        XCTAssertEqual(record.start, try XCTUnwrap(ToolDates.read("2026-09-29")).date)
        XCTAssertEqual(record.end, days.date(byAdding: .day, value: 1, to: record.start))
        let flagged = await tool.run(["add", "Trip", "--all-day", "--start", "2026-10-02T09:00", "--end", "2026-10-04T08:00"])
        XCTAssertEqual(flagged.text, "added: e2 | Trip | all day 2026-10-02 to 2026-10-04 | Home\n")
    }

    // MARK: Notify

    func testNotifySchedulesListsAndCancelsOnlyItsOwn() async {
        let scheduler = Scheduler()
        let now = noon
        let tool = NotifyTool(scheduler: scheduler, authorizer: Permission("Notifications"), broker: PermissionBroker(),
                              now: { now }, makeID: { "topo-abc" })
        let later = await tool.run(["Stretch", "Your back will thank you", "--in", "15m"])
        XCTAssertEqual(later.status, ToolReply.ok, later.text)
        XCTAssertEqual(scheduler.scheduled.first?.due, now.addingTimeInterval(900))
        let listed = await tool.run(["list"])
        XCTAssertEqual(listed.text, "topo-abc | Stretch | at \(ToolDates.write(now.addingTimeInterval(900)))\n")
        let reply4 = await tool.run(["cancel", "someone-else"])
        XCTAssertEqual(reply4.status, ToolReply.failed)
        let reply5 = await tool.run(["cancel", "topo-abc"])
        XCTAssertEqual(reply5.text, "cancelled: topo-abc\n")
        let reply6 = await tool.run(["Past", "--at", "2026-09-26T10:00:00Z"])
        XCTAssertEqual(reply6.status, ToolReply.usage)
        let reply7 = await tool.run(["x", "--at", "2026-09-27T10:00", "--in", "5m"])
        XCTAssertEqual(reply7.status, ToolReply.usage)
        let reply8 = await tool.run(["x", "--in", "soon"])
        XCTAssertEqual(reply8.status, ToolReply.usage)
        let reply9 = await tool.run([])
        XCTAssertEqual(reply9.status, ToolReply.usage)
    }

    /// `--action ID:TITLE` puts buttons on the notification, in the order given, its payload naming
    /// the notification's own id; a notification without one carries none.
    func testNotifyActionsTravelWithTheNotification() async throws {
        let scheduler = Scheduler()
        let noon = noon
        let tool = NotifyTool(scheduler: scheduler, authorizer: Permission("Notifications"), broker: PermissionBroker(),
                              now: { noon }, makeID: { "topo-abc" }, buttonsHeld: false)
        let reply = await tool.run(["Start the sprint?", "Seven items", "--action", "ok:OK", "--action=later:Not now", "--in", "5m"])
        XCTAssertEqual(reply.status, ToolReply.ok, reply.text)
        XCTAssertTrue(reply.text.hasSuffix(" | buttons ok, later\n"), reply.text)
        let buttons = try XCTUnwrap(scheduler.buttons["topo-abc"])
        XCTAssertEqual(buttons, NoticeButtons(notice: "topo-abc", buttons: [.init(id: "ok", title: "OK"), .init(id: "later", title: "Not now")]))
        XCTAssertEqual(NoticeButtons.read(userInfo: buttons.userInfo, notification: "topo-abc"), buttons)
        let plain = NotifyTool(scheduler: scheduler, authorizer: Permission("Notifications"), broker: PermissionBroker(),
                               now: { noon }, makeID: { "topo-def" })
        _ = await plain.run(["Stretch"])
        XCTAssertNil(scheduler.buttons["topo-def"])
        XCTAssertEqual(scheduler.scheduled.count, 2)
        // Every form of the send carries them: now, at a time, after a span.
        for (index, timing) in [[], ["--at", "2026-09-27T10:00"], ["--in", "90s"]].enumerated() {
            let tool = NotifyTool(scheduler: scheduler, authorizer: Permission("Notifications"), broker: PermissionBroker(),
                                  now: { noon }, makeID: { "topo-t\(index)" }, buttonsHeld: false)
            let sent = await tool.run(["x", "--action", "ok:OK"] + timing)
            XCTAssertEqual(sent.status, ToolReply.ok, sent.text)
            XCTAssertEqual(scheduler.buttons["topo-t\(index)"]?.buttons.map(\.id), ["ok"], "\(timing)")
        }
    }

    /// A button the payload could not carry is refused at the send, and nothing is scheduled: a
    /// fifth, an id twice, an id or a title out of bounds, one with no title, and `--action` on a
    /// form that is not a send.
    func testNotifyRefusesAButtonItCannotCarry() async {
        let scheduler = Scheduler()
        let tool = NotifyTool(scheduler: scheduler, authorizer: Permission("Notifications"), broker: PermissionBroker(), buttonsHeld: false)
        let five = (1...5).flatMap { ["--action", "b\($0):B\($0)"] }
        for arguments in [["x"] + five, ["x", "--action", "ok:OK", "--action", "ok:Yes"], ["x", "--action", "OK:OK"],
                          ["x", "--action", "a.b:OK"], ["x", "--action", "ok"], ["x", "--action", "ok:"],
                          ["x", "--action", "ok:" + String(repeating: "x", count: 33)], ["list", "--action", "ok:OK"],
                          ["cancel", "topo-abc", "--action", "ok:OK"]] {
            let reply = await tool.run(arguments)
            XCTAssertEqual(reply.status, ToolReply.usage, "\(arguments): \(reply.text)")
        }
        XCTAssertTrue(scheduler.scheduled.isEmpty)
        let four = await tool.run(["x"] + (1...4).flatMap { ["--action", "b\($0):B\($0)"] })
        XCTAssertEqual(four.status, ToolReply.ok, four.text)
    }

    /// `--unlock` sets every button's unlock flag, which the payload carries to the surfaces as
    /// `.authenticationRequired`, and nothing more; on a send with no button, or on a form that is
    /// not a send, it is refused and nothing is scheduled.
    func testNotifyUnlockSetsEveryButtonsFlag() async throws {
        let scheduler = Scheduler()
        let noon = noon
        let tool = NotifyTool(scheduler: scheduler, authorizer: Permission("Notifications"), broker: PermissionBroker(),
                              now: { noon }, makeID: { "topo-abc" }, buttonsHeld: false)
        let reply = await tool.run(["Open the door?", "--action", "yes:Yes", "--action", "no:No", "--unlock"])
        XCTAssertEqual(reply.status, ToolReply.ok, reply.text)
        let buttons = try XCTUnwrap(scheduler.buttons["topo-abc"])
        // The flag and nothing more: no other part of a button moves with it.
        let flagged = [NoticeButtons.Button(id: "yes", title: "Yes", unlock: true), NoticeButtons.Button(id: "no", title: "No", unlock: true)]
        XCTAssertEqual(buttons.buttons, flagged)
        let read = try XCTUnwrap(NoticeButtons.read(userInfo: buttons.userInfo, notification: "topo-abc"))
        XCTAssertEqual(read.buttons, flagged)
        XCTAssertEqual(read.actions(on: .phone).map(\.options), [.authenticationRequired, .authenticationRequired])
        let plain = NotifyTool(scheduler: scheduler, authorizer: Permission("Notifications"), broker: PermissionBroker(),
                               now: { noon }, makeID: { "topo-def" }, buttonsHeld: false)
        _ = await plain.run(["x", "--action", "ok:OK"])
        XCTAssertEqual(scheduler.buttons["topo-def"]?.buttons.map(\.unlock), [false])
        let count = scheduler.scheduled.count
        for arguments in [["x", "--unlock"], ["list", "--unlock"], ["taps", "--unlock"]] {
            let refused = await tool.run(arguments)
            XCTAssertEqual(refused.status, ToolReply.usage, "\(arguments): \(refused.text)")
        }
        XCTAssertEqual(scheduler.scheduled.count, count)
    }

    /// Every build holds a notice's buttons back until the watch can answer (#967): `--action` and
    /// `--unlock` are refused with the reason and nothing is scheduled, and a plain notification
    /// still goes. The tool as the app makes it is the one asked, so a build that lets a button
    /// through fails here.
    func testEveryBuildHoldsANoticesButtons() async {
        XCTAssertTrue(NoticeButtons.held)
        let scheduler = Scheduler()
        let tool = NotifyTool(scheduler: scheduler, authorizer: Permission("Notifications"), broker: PermissionBroker())
        for arguments in [["x", "--action", "ok:OK"], ["x", "--action=ok:OK", "--in", "5m"], ["x", "--action", "yes:Yes", "--unlock"], ["x", "--unlock"]] {
            let reply = await tool.run(arguments)
            XCTAssertEqual(reply.status, ToolReply.failed, "\(arguments): \(reply.text)")
            XCTAssertTrue(reply.text.contains(NotifyTool.heldRefusal), reply.text)
        }
        XCTAssertTrue(scheduler.scheduled.isEmpty)
        let plain = await tool.run(["Stretch"])
        XCTAssertEqual(plain.status, ToolReply.ok, plain.text)
        XCTAssertEqual(scheduler.scheduled.count, 1)
        XCTAssertTrue(scheduler.buttons.isEmpty)
    }

    /// `topo notify taps` lists the notices' taps the app kept, newest first, as ids and statuses
    /// only, and asks for no permission.
    func testNotifyTapsListsThemNewestFirstAndAsksForNothing() async {
        let now = noon
        let kept = [SurfaceStore.NoticeTap(time: now.addingTimeInterval(-60), notice: "topo-abc", button: "ok", kind: "answer", status: "tapped"),
                    SurfaceStore.NoticeTap(time: now, notice: "topo-def", button: nil, kind: "dismiss", status: "dismissed")]
        let permission = Permission("Notifications", .undetermined)
        let tool = NotifyTool(scheduler: Scheduler(), authorizer: permission, broker: PermissionBroker(), taps: { kept })
        let reply = await tool.run(["taps"])
        XCTAssertEqual(reply.status, ToolReply.ok, reply.text)
        XCTAssertEqual(reply.text, "topo-def | - | dismiss | dismissed | at \(ToolDates.write(now))\n"
            + "topo-abc | ok | answer | tapped | at \(ToolDates.write(now.addingTimeInterval(-60)))\n")
        XCTAssertEqual(permission.prompts, 0)
        let none = NotifyTool(scheduler: Scheduler(), authorizer: permission, broker: PermissionBroker(), taps: { [] })
        let empty = await none.run(["taps"])
        XCTAssertEqual(empty.text, "no notice's button has been pressed or swiped away\n")
        // No app group is not no tap: it is said as a failure the mind can tell apart.
        let unsigned = NotifyTool(scheduler: Scheduler(), authorizer: permission, broker: PermissionBroker(), taps: { nil })
        let noGroup = await unsigned.run(["taps"])
        XCTAssertEqual(noGroup.status, ToolReply.failed, noGroup.text)
        XCTAssertTrue(noGroup.text.contains("no app group"), noGroup.text)
    }

    /// What has been shown and is still in Notification Center is listed newest first, the
    /// ones iCloud delivered (a reply's, the hub's) among them, whose ids Topo did not choose.
    func testNotifyDeliveredListsEveryOneNewestFirst() async {
        let scheduler = Scheduler()
        let now = noon
        scheduler.shown = [DeliveredNotification(id: "9F1C", title: "A reply", at: now.addingTimeInterval(-7200)),
                           DeliveredNotification(id: "topo-old", title: "Stretch", at: now.addingTimeInterval(-3600)),
                           DeliveredNotification(id: "topo-new", title: "Two\nlines", at: now)]
        let tool = NotifyTool(scheduler: scheduler, authorizer: Permission("Notifications"), broker: PermissionBroker())
        let reply = await tool.run(["delivered"])
        XCTAssertEqual(reply.text, "topo-new | Two lines | shown \(ToolDates.write(now))\n"
            + "topo-old | Stretch | shown \(ToolDates.write(now.addingTimeInterval(-3600)))\n"
            + "9F1C | A reply | shown \(ToolDates.write(now.addingTimeInterval(-7200)))\n")
        scheduler.shown = []
        let none = await tool.run(["delivered"])
        XCTAssertEqual(none.text, "nothing of Topo's is in Notification Center\n")
    }

    /// `topo notify settings` says whether there is a permission, so it asks for none: a phone
    /// that has never been asked is told so and no prompt goes up.
    func testNotifySettingsAsksForNothing() async {
        let permission = Permission("Notifications", .undetermined)
        let tool = NotifyTool(scheduler: Scheduler(), authorizer: permission, broker: PermissionBroker())
        let reply = await tool.run(["settings"])
        XCTAssertEqual(reply.status, ToolReply.ok, reply.text)
        XCTAssertEqual(reply.text, """
        authorization: allowed
        alerts: on (banners that leave by themselves)
        sound: off
        lock screen: on
        notification center: on
        time sensitive: not available
        scheduled summary: off
        previews: when unlocked

        """)
        XCTAssertEqual(permission.prompts, 0)
        let denied = Permission("Notifications", .denied)
        let refused = NotifyTool(scheduler: Scheduler(), authorizer: denied, broker: PermissionBroker())
        let stillSaid = await refused.run(["settings"])
        XCTAssertEqual(stillSaid.status, ToolReply.ok, stillSaid.text)
        let listed = await refused.run(["delivered"])
        XCTAssertEqual(listed.status, ToolReply.denied, listed.text)
    }

    /// The words the settings are said in, off UserNotifications' own values.
    func testNotificationSettingsAreSaidInWords() {
        XCTAssertEqual(UserNotificationScheduler.word(UNNotificationSetting.enabled), "on")
        XCTAssertEqual(UserNotificationScheduler.word(UNNotificationSetting.disabled), "off")
        XCTAssertEqual(UserNotificationScheduler.word(UNNotificationSetting.notSupported), "not available")
        XCTAssertEqual(UserNotificationScheduler.word(UNAuthorizationStatus.notDetermined), "never asked")
        XCTAssertEqual(UserNotificationScheduler.word(UNAuthorizationStatus.provisional), "provisional (delivered quietly)")
        XCTAssertEqual(UserNotificationScheduler.word(UNAlertStyle.alert), "banners that stay")
        XCTAssertEqual(UserNotificationScheduler.word(UNShowPreviewsSetting.whenAuthenticated), "when unlocked")
    }

    // MARK: One event, one reminder

    func testCalendarShowSaysWhoIsInvitedAndTheNotesWhole() async {
        let store = Events()
        let start = noon, end = noon.addingTimeInterval(1800)
        store.records = [EventRecord(id: "e1", title: "Standup", calendar: "Work", start: start, end: end, allDay: false, location: "Room 4"),
                         EventRecord(id: "e2", title: "Review", calendar: "Work", start: start, end: end, allDay: false, location: nil)]
        store.details["e1"] = ItemDetail(notes: "Bring the numbers.\nAnd the laptop.", link: "https://example.com/meet",
                                         alarms: ["15m before"], status: "confirmed", availability: "busy",
                                         organizer: "Priya | priya@example.com | accepted | chair",
                                         attendees: ["Priya | priya@example.com | accepted | chair", "Sam | accepted | the person"])
        store.details["e2"] = ItemDetail(repeats: ["every 2 weeks on Monday"])
        let tool = CalendarTool(store: store, authorizer: Permission("Calendars"), broker: PermissionBroker())
        let shown = await tool.run(["show", "e1"])
        XCTAssertEqual(shown.text, """
        title: Standup
        when: \(ToolDates.write(start)) to \(ToolDates.write(end))
        calendar: Work
        location: Room 4
        status: confirmed
        shows as: busy
        link: https://example.com/meet
        organizer: Priya | priya@example.com | accepted | chair
        attendee: Priya | priya@example.com | accepted | chair
        attendee: Sam | accepted | the person
        alarm: 15m before
        notes: Bring the numbers. And the laptop.

        """)
        // An event that repeats is the first of its series, and its time is said as that.
        let series = await tool.run(["show", "e2"])
        XCTAssertEqual(series.text, """
        title: Review
        first: \(ToolDates.write(start)) to \(ToolDates.write(end))
        calendar: Work
        repeats: every 2 weeks on Monday

        """)
        let missing = await tool.run(["show", "e9"])
        XCTAssertEqual(missing.status, ToolReply.failed)
        XCTAssertEqual(missing.text, "topo: no event with the id e9\n")
        for arguments in [["show"], ["show", "e1", "e2"], ["show", "e1", "--calendar", "Work"]] {
            let reply = await tool.run(arguments)
            XCTAssertEqual(reply.status, ToolReply.usage, "\(arguments): \(reply.text)")
        }
    }

    func testRemindersShowSaysThePriorityAndWhenItRepeats() async {
        let store = Reminders()
        store.records = [ReminderRecord(id: "r1", title: "Water the plants", list: "Home",
                                        due: ToolDates.Reading(date: noon, hasTime: false), done: false, notes: "The fern\ntoo")]
        store.details["r1"] = ItemDetail(link: "https://example.com/fern", repeats: ["every week"], alarms: ["at the start"], starts: "2026-09-20", priority: "high")
        let tool = RemindersTool(store: store, authorizer: Permission(), broker: PermissionBroker())
        let shown = await tool.run(["show", "r1"])
        XCTAssertEqual(shown.text, """
        title: Water the plants
        list: Home
        due \(ToolDates.day(noon))
        not done
        starts: 2026-09-20
        priority: high
        link: https://example.com/fern
        repeats: every week
        alarm: at the start
        notes: The fern too

        """)
        let missing = await tool.run(["show", "r9"])
        XCTAssertEqual(missing.status, ToolReply.failed)
        let misused = await tool.run(["show"])
        XCTAssertEqual(misused.status, ToolReply.usage)
        let optioned = await tool.run(["show", "r1", "--list", "Home"])
        XCTAssertEqual(optioned.status, ToolReply.usage)
    }

    /// EventKit's rules and alarms as `show` says them, off EventKit's own objects: none of these
    /// needs a permission or a store.
    func testARuleAndAnAlarmAreSaidInWords() {
        let weekly = EKRecurrenceRule(recurrenceWith: .weekly, interval: 1, end: nil)
        XCTAssertEqual(EventKitStore.repeats(weekly), "every week")
        let counted = EKRecurrenceRule(recurrenceWith: .weekly, interval: 2,
                                       daysOfTheWeek: [EKRecurrenceDayOfWeek(.monday), EKRecurrenceDayOfWeek(.thursday)],
                                       daysOfTheMonth: nil, monthsOfTheYear: nil, weeksOfTheYear: nil, daysOfTheYear: nil,
                                       setPositions: nil, end: EKRecurrenceEnd(occurrenceCount: 12))
        XCTAssertEqual(EventKitStore.repeats(counted), "every 2 weeks on Monday, Thursday (weeks from Monday), 12 times")
        let until = EKRecurrenceRule(recurrenceWith: .monthly, interval: 1, end: EKRecurrenceEnd(end: noon))
        XCTAssertEqual(EventKitStore.repeats(until), "every month until \(ToolDates.write(noon))")
        func monthly(_ days: [EKRecurrenceDayOfWeek]? = nil, dates: [NSNumber]? = nil, positions: [NSNumber]? = nil) -> String {
            EventKitStore.repeats(EKRecurrenceRule(recurrenceWith: .monthly, interval: 1, daysOfTheWeek: days, daysOfTheMonth: dates,
                                                   monthsOfTheYear: nil, weeksOfTheYear: nil, daysOfTheYear: nil, setPositions: positions, end: nil))
        }
        XCTAssertEqual(monthly([EKRecurrenceDayOfWeek(.tuesday, weekNumber: 2)]), "every month on the 2nd Tuesday")
        XCTAssertEqual(monthly([EKRecurrenceDayOfWeek(.friday, weekNumber: -1)]), "every month on the last Friday")
        XCTAssertEqual(monthly(dates: [1, 15, -1]), "every month on the 1st, 15th, last of the month")
        XCTAssertEqual(monthly([EKRecurrenceDayOfWeek(.monday), EKRecurrenceDayOfWeek(.tuesday)], positions: [-1]),
                       "every month on Monday, Tuesday (only the last of those days)")
        let yearly = EKRecurrenceRule(recurrenceWith: .yearly, interval: 1, daysOfTheWeek: nil, daysOfTheMonth: nil, monthsOfTheYear: [3, 9],
                                      weeksOfTheYear: nil, daysOfTheYear: nil, setPositions: nil, end: nil)
        XCTAssertEqual(EventKitStore.repeats(yearly), "every year in March, September")
        func ofTheYear(weeks: [NSNumber]? = nil, days: [NSNumber]? = nil) -> String {
            EventKitStore.repeats(EKRecurrenceRule(recurrenceWith: .yearly, interval: 1, daysOfTheWeek: nil, daysOfTheMonth: nil,
                                                   monthsOfTheYear: nil, weeksOfTheYear: weeks, daysOfTheYear: days, setPositions: nil, end: nil))
        }
        XCTAssertEqual(ofTheYear(days: [100]), "every year on the 100th day of the year")
        XCTAssertEqual(ofTheYear(days: [200, -1]), "every year on the 200th, last day of the year")
        XCTAssertEqual(ofTheYear(weeks: [3, 22]), "every year in the 3rd, 22nd week of the year (weeks from Monday)")
        // Which Sunday is in week 1, or is the first of a week's days, is the week's first day's to say.
        // Mutant: the first day said of rules of every few weeks alone, which makes each pair one answer.
        final class SundayWeeks: EKRecurrenceRule {
            override var firstDayOfTheWeek: Int { 1 }
        }
        func onSunday(_ rule: EKRecurrenceRule.Type, _ frequency: EKRecurrenceFrequency, weeks: [NSNumber]? = nil, positions: [NSNumber]? = nil) -> String {
            EventKitStore.repeats(rule.init(recurrenceWith: frequency, interval: 1,
                                            daysOfTheWeek: [EKRecurrenceDayOfWeek(.sunday), EKRecurrenceDayOfWeek(.monday)], daysOfTheMonth: nil,
                                            monthsOfTheYear: nil, weeksOfTheYear: weeks, daysOfTheYear: nil, setPositions: positions, end: nil))
        }
        XCTAssertEqual(onSunday(EKRecurrenceRule.self, .yearly, weeks: [1]),
                       "every year on Sunday, Monday in the 1st week of the year (weeks from Monday)")
        XCTAssertEqual(onSunday(SundayWeeks.self, .yearly, weeks: [1]),
                       "every year on Sunday, Monday in the 1st week of the year (weeks from Sunday)")
        XCTAssertEqual(onSunday(EKRecurrenceRule.self, .weekly, positions: [1]),
                       "every week on Sunday, Monday (weeks from Monday) (only the 1st of those days)")
        XCTAssertEqual(onSunday(SundayWeeks.self, .weekly, positions: [1]),
                       "every week on Sunday, Monday (weeks from Sunday) (only the 1st of those days)")
        XCTAssertEqual(onSunday(SundayWeeks.self, .weekly), "every week on Sunday, Monday")
        XCTAssertEqual([11, 12, 13, 21, 22, 23, -2].map(EventKitStore.nth), ["11th", "12th", "13th", "21st", "22nd", "23rd", "2nd to last"])

        XCTAssertEqual(EventKitStore.alarm(EKAlarm(relativeOffset: -900)), "15m before")
        XCTAssertEqual(EventKitStore.alarm(EKAlarm(relativeOffset: 0)), "at the start")
        XCTAssertEqual(EventKitStore.alarm(EKAlarm(relativeOffset: 7200)), "2h after")
        XCTAssertEqual(EventKitStore.alarm(EKAlarm(absoluteDate: noon)), "at \(ToolDates.write(noon))")
        XCTAssertEqual(EventKitStore.span(90), "1m 30s")
        XCTAssertEqual(EventKitStore.span(5400), "1h 30m")
        XCTAssertEqual(EventKitStore.span(86400), "1d")
        func fence(_ title: String, _ proximity: EKAlarmProximity, radius: Double = 0, at middle: CLLocation? = nil) -> String {
            let place = EKStructuredLocation(title: title)
            place.radius = radius
            place.geoLocation = middle
            let alarm = EKAlarm()
            alarm.structuredLocation = place
            alarm.proximity = proximity
            return EventKitStore.alarm(alarm)
        }
        XCTAssertEqual(fence("Work", .leave), "on leaving Work")
        XCTAssertEqual(fence("Home", .enter, radius: 100, at: CLLocation(latitude: 37.76, longitude: -122.42)),
                       "on arriving at Home (37.76000, -122.42000, within 100 m)")
        XCTAssertEqual(fence("Home", .none), "at Home, arriving or leaving not said")
        let timed = EKAlarm(relativeOffset: -900)
        timed.structuredLocation = EKStructuredLocation(title: "Work")
        timed.proximity = .leave
        XCTAssertEqual(EventKitStore.alarm(timed), "on leaving Work, 15m before")
        XCTAssertEqual(EventKitStore.word(EKParticipantType.room), "room")
        XCTAssertEqual(EventKitStore.word(EKParticipantType.person), nil)
        XCTAssertEqual(EventKitStore.day(DateComponents(year: 2026, month: 9, day: 20)), "2026-09-20")
        // A day with no time is that day here, whatever time zone it is held with: the two zones are
        // the ends of the clock, so one of them is another day's midnight wherever this runs.
        // Mutant: the components read in their own zone.
        for hours in [14, -12] {
            let zone = TimeZone(secondsFromGMT: hours * 3600)
            XCTAssertEqual(EventKitStore.day(DateComponents(timeZone: zone, year: 2026, month: 9, day: 20)), "2026-09-20")
            let timed = DateComponents(timeZone: zone, year: 2026, month: 9, day: 20, hour: 9)
            XCTAssertEqual(EventKitStore.date(timed), Calendar(identifier: .gregorian).date(from: timed))
        }

        XCTAssertEqual(EventKitStore.priority(0), nil)
        XCTAssertEqual(EventKitStore.priority(1), "high")
        XCTAssertEqual(EventKitStore.priority(5), "medium")
        XCTAssertEqual(EventKitStore.priority(9), "low")
        XCTAssertEqual(EventKitStore.word(EKParticipantStatus.pending), "not answered")
        XCTAssertEqual(EventKitStore.word(EKEventStatus.canceled), "cancelled")
        XCTAssertEqual(EventKitStore.word(EKEventAvailability.notSupported), nil)
    }

    // MARK: Contacts and location

    func testContactsSearchAndShow() async {
        let tool = ContactsTool(directory: Directory(), authorizer: Permission("Contacts"), broker: PermissionBroker())
        let reply10 = await tool.run(["search", "helen"])
        XCTAssertEqual(reply10.text,
                       "c1 | Helen du Rose | mobile +44 7700 900123 | home helen@example.com\n")
        let reply11 = await tool.run(["search", "nobody"])
        XCTAssertEqual(reply11.text, "nobody found for nobody\n")
        let reply12 = await tool.run(["show", "c1"])
        XCTAssertEqual(reply12.text,
                       "name: Helen du Rose\nphone: mobile +44 7700 900123\nemail: home helen@example.com\nbirthday: --03-14\n")
        let reply13 = await tool.run(["show", "c9"])
        XCTAssertEqual(reply13.status, ToolReply.failed)
        let reply14 = await tool.run(["add", "someone"])
        XCTAssertEqual(reply14.status, ToolReply.usage)
    }

    func testContactsGroupsAndWhoIsInOne() async {
        let tool = ContactsTool(directory: Directory(), authorizer: Permission("Contacts"), broker: PermissionBroker())
        let groups = await tool.run(["groups"])
        XCTAssertEqual(groups.text, "g1 | Family | iCloud\ng2 | Climbing\n")
        let family = await tool.run(["group", "g1"])
        XCTAssertEqual(family.text, "c1 | Helen du Rose\nc2 | Krista | Somewhere\n")
        let empty = await tool.run(["group", "g2"])
        XCTAssertEqual(empty.text, "nobody is in that group\n")
        // No such group is a failure that says so, never an empty group.
        let missing = await tool.run(["group", "g9"])
        XCTAssertEqual(missing.status, ToolReply.failed)
        XCTAssertEqual(missing.text, "topo: no group with the id g9\n")
        for arguments in [["groups", "extra"], ["group"], ["group", "g1", "g2"]] {
            let reply = await tool.run(arguments)
            XCTAssertEqual(reply.status, ToolReply.usage, "\(arguments): \(reply.text)")
        }
    }

    /// A group of more people than a listing carries says how many it left out.
    func testAGroupsListingIsBounded() async {
        struct Crowd: ContactDirectory {
            func search(_ query: String) async throws -> [ContactRecord] { [] }
            func contact(id: String) async throws -> ContactRecord? { nil }
            func groups() async throws -> [ContactGroup] { [] }
            func members(group id: String) async throws -> [ContactRecord]? {
                (0..<(ContactsTool.listed + 5)).map { ContactRecord(id: "c\($0)", name: "Person \($0)") }
            }
        }
        let tool = ContactsTool(directory: Crowd(), authorizer: Permission("Contacts"), broker: PermissionBroker())
        let reply = await tool.run(["group", "g1"])
        let lines = reply.text.split(separator: "\n")
        XCTAssertEqual(lines.count, ContactsTool.listed + 1)
        XCTAssertEqual(lines.last, "and 5 more")
        let none = await tool.run(["groups"])
        XCTAssertEqual(none.text, "the person keeps no groups\n")
    }

    /// Everything a card carries is said, a field a line, in one order.
    func testContactsShowSaysTheWholeCard() async {
        struct One: ContactDirectory {
            func search(_ query: String) async throws -> [ContactRecord] { [] }
            func contact(id: String) async throws -> ContactRecord? {
                ContactRecord(id: "c1", name: "Helen du Rose", organization: "Somewhere", phones: ["mobile +44 7700 900123"],
                              emails: ["home helen@example.com"], birthday: "--03-14", addresses: ["home 1 High Street, Leeds"],
                              nickname: "Hels", jobTitle: "Engineer", department: "Bridges", urls: ["homepage https://example.com"],
                              dates: ["anniversary 2010-06-12"], relations: ["sister Ada Example"], profiles: ["Mastodon | helen"])
            }
            func groups() async throws -> [ContactGroup] { [] }
            func members(group id: String) async throws -> [ContactRecord]? { nil }
        }
        let tool = ContactsTool(directory: One(), authorizer: Permission("Contacts"), broker: PermissionBroker())
        let reply = await tool.run(["show", "c1"])
        XCTAssertEqual(reply.text, """
        name: Helen du Rose
        nickname: Hels
        organization: Somewhere
        department: Bridges
        job: Engineer
        phone: mobile +44 7700 900123
        email: home helen@example.com
        birthday: --03-14
        date: anniversary 2010-06-12
        address: home 1 High Street, Leeds
        link: homepage https://example.com
        related: sister Ada Example
        profile: Mastodon | helen

        """)
    }

    /// The dates a card holds are written as the birthday is: with a year only where the card has one.
    func testACardsDatesAreWrittenWithAYearOnlyWhereItHasOne() {
        XCTAssertEqual(ContactStoreDirectory.day(DateComponents(year: 2010, month: 6, day: 12)), "2010-06-12")
        XCTAssertEqual(ContactStoreDirectory.day(DateComponents(month: 3, day: 14)), "--03-14")
        XCTAssertNil(ContactStoreDirectory.day(DateComponents(year: 2010)))
    }

    /// Codex on #214: the adapter sends a phone number to Contacts' phone matcher and an address
    /// to its email matcher, not both to the name matcher the fake stands for. Whether Contacts
    /// then finds the person is the device's to show.
    func testContactsSearchSendsNumbersAndAddressesToTheirMatchers() {
        for query in ["+44 7700 900123", "07700 900123", "(415) 555-0100", "415-555-0100", "+447700900123"] {
            XCTAssertEqual(ContactStoreDirectory.match(for: query), .phone, query)
        }
        for query in ["helen@example.com", "Helen@Example.COM"] {
            XCTAssertEqual(ContactStoreDirectory.match(for: query), .email, query)
        }
        for query in ["helen", "Helen du Rose", "Flat 4", "Apartment 12B"] {
            XCTAssertEqual(ContactStoreDirectory.match(for: query), .name, query)
        }
    }

    func testLocationSaysHowGoodTheFixIs() async {
        let now = noon
        let tool = LocationTool(locator: Place(at: now.addingTimeInterval(-3)), authorizer: Permission("Location"),
                                broker: PermissionBroker(), now: { now })
        let reply = await tool.run([])
        XCTAssertEqual(reply.status, ToolReply.ok)
        XCTAssertTrue(reply.text.hasPrefix("latitude 37.76000\nlongitude -122.42000\naccuracy 12 m (approximate"), reply.text)
        XCTAssertTrue(reply.text.contains("(3 s ago)"), reply.text)
        XCTAssertTrue(reply.text.hasSuffix("place (nearest address) Mission District, San Francisco\n"), reply.text)
        let reply15 = await tool.run(["precise"])
        XCTAssertEqual(reply15.status, ToolReply.usage)
        // The fake's fix measured no altitude, speed, course or floor, so none is said.
        for word in ["altitude", "speed", "course", "floor"] { XCTAssertFalse(reply.text.contains(word), reply.text) }
    }

    /// Altitude, speed, course and floor are each said only where Core Location measured one: a
    /// value it did not is nil in the fix, and one that is not a number is not said either.
    func testLocationSaysMotionOnlyWhereItWasMeasured() {
        var fix = LocationFix(latitude: 37.76, longitude: -122.42, accuracy: 12, at: noon, precise: true, place: nil)
        XCTAssertEqual(LocationTool.motion(fix), [])
        fix.altitude = 61.4
        fix.altitudeAccuracy = 3.6
        fix.speed = 1.24
        fix.course = 271.2
        fix.floor = 3
        XCTAssertEqual(LocationTool.motion(fix), ["altitude 61 m (within 4 m)", "speed 1.2 m/s", "course 271 degrees from north", "floor 3"])
        fix.altitudeAccuracy = nil
        fix.speed = .nan
        fix.course = -1
        fix.floor = nil
        XCTAssertEqual(LocationTool.motion(fix), ["altitude 61 m"])
        fix.altitude = .infinity
        XCTAssertEqual(LocationTool.motion(fix), [])
    }

    /// Review focus 9's other half: making the tools asks for nothing, so launch raises no prompt.
    /// Each prompt is raised only through the broker, from a call.
    func testMakingTheToolsAsksNothing() async {
        let permissions = ["Reminders", "Calendars", "Notifications", "Contacts", "Location"].map { Permission($0, .undetermined) }
        let broker = PermissionBroker()
        _ = RemindersTool(store: Reminders(), authorizer: permissions[0], broker: broker)
        _ = CalendarTool(store: Events(), authorizer: permissions[1], broker: broker)
        _ = NotifyTool(scheduler: Scheduler(), authorizer: permissions[2], broker: broker)
        _ = ContactsTool(directory: Directory(), authorizer: permissions[3], broker: broker)
        _ = LocationTool(locator: Place(at: noon), authorizer: permissions[4], broker: broker)
        XCTAssertEqual(permissions.map(\.prompts), [0, 0, 0, 0, 0])
    }

    /// Codex on #214: a notification that comes due with the app in front is shown, which iOS does
    /// only when the app's notification delegate says so. The host app's launch has run, so the
    /// delegate is the one the running app installed, and it is called as iOS calls it: through
    /// its Objective-C selector, with a completion handler. No `UNNotification` can be made
    /// outside iOS, so it is given none; the delegate does not read it. That iOS then draws the
    /// banner is the device's to show.
    @MainActor
    func testANotificationDueWithTheAppInFrontIsShown() async throws {
        let delegate = try XCTUnwrap(UNUserNotificationCenter.current().delegate as? TopoAppDelegate)
        let selector = #selector(UNUserNotificationCenterDelegate.userNotificationCenter(_:willPresent:withCompletionHandler:))
        XCTAssertTrue(delegate.responds(to: selector))
        typealias WillPresent = @convention(c) (AnyObject, Selector, UNUserNotificationCenter, UNNotification?,
                                                @escaping @convention(block) (UNNotificationPresentationOptions) -> Void) -> Void
        let willPresent = unsafeBitCast(delegate.method(for: selector), to: WillPresent.self)
        let options = await withCheckedContinuation { (continuation: CheckedContinuation<UNNotificationPresentationOptions, Never>) in
            willPresent(delegate, selector, .current(), nil) { continuation.resume(returning: $0) }
        }
        XCTAssertEqual(options, [.banner, .list, .sound])
    }

    // MARK: Round 2

    /// Codex on #214: `topo notify cancel` and `topo notify list extra` are malformed forms, not
    /// notifications titled cancel and list, and ask nothing.
    func testNotifysOwnWordsAreNeverTitles() async {
        let scheduler = Scheduler()
        let permission = Permission("Notifications", .undetermined)
        let tool = NotifyTool(scheduler: scheduler, authorizer: permission, broker: PermissionBroker())
        for arguments in [["cancel"], ["list", "extra"], ["cancel", "topo-a", "topo-b"], ["cancel", "--in", "5m"], ["list", "Stretch", "--in", "5m"],
                          ["delivered", "extra"], ["settings", "extra"], ["taps", "extra"], ["taps", "--in", "5m"], ["delivered", "--in", "5m"], ["settings", "--at", "2026-09-27T10:00"]] {
            let reply = await tool.run(arguments)
            XCTAssertEqual(reply.status, ToolReply.usage, "\(arguments): \(reply.text)")
        }
        XCTAssertTrue(scheduler.scheduled.isEmpty)
        XCTAssertEqual(permission.prompts, 0)
    }

    /// Codex on #214: two accounts each with a Work: the bare name is a usage error naming both,
    /// and either is reached by its title with its account or by its id.
    func testACalendarNameTwoAccountsShareIsNeverGuessed() async {
        let store = Events()
        let tool = CalendarTool(store: store, authorizer: Permission("Calendars"), broker: PermissionBroker())
        let listed = await tool.run(["calendars"])
        XCTAssertEqual(listed.text, "k1 | Home (iCloud)\nk2 | Work (iCloud)\nk3 | Work (Google)\n")
        let meeting = ["add", "Meeting", "--start", "2026-09-29T09:00", "--end", "2026-09-29T10:00", "--calendar"]
        let bare = await tool.run(meeting + ["Work"])
        XCTAssertEqual(bare.status, ToolReply.usage, bare.text)
        XCTAssertEqual(bare.text, "topo: 2 calendars match Work: Work (iCloud), id k2; Work (Google), id k3. Name one by its id\n")
        XCTAssertTrue(store.records.isEmpty)
        let qualified = await tool.run(meeting + ["work (google)"])
        XCTAssertEqual(qualified.status, ToolReply.ok, qualified.text)
        XCTAssertTrue(qualified.text.hasSuffix("| Work (Google)\n"), qualified.text)
        let byID = await tool.run(meeting + ["k2"])
        XCTAssertTrue(byID.text.hasSuffix("| Work (iCloud)\n"), byID.text)
        let only = await tool.run(meeting + ["home"])
        XCTAssertTrue(only.text.hasSuffix("| Home (iCloud)\n"), only.text)
        let none = await tool.run(meeting + ["Gym"])
        XCTAssertEqual(none.status, ToolReply.failed, none.text)
        XCTAssertEqual(none.text, "topo: no calendar called Gym; there are Home (iCloud), Work (iCloud), Work (Google)\n")
    }

    /// Codex on #214: one calendar titled Work in iCloud and one titled `Work (iCloud)` in Google:
    /// `Work (iCloud)` is the first's qualified name and the second's title, so it saves to
    /// neither and lists both with their ids. Each is still reached by its id, and a reminder
    /// list is chosen by the same rule.
    func testANameThatReadsTwoWaysIsNeverGuessed() throws {
        let pair = [CalendarRecord(id: "c1", title: "Work", account: "iCloud"),
                    CalendarRecord(id: "c2", title: "Work (iCloud)", account: "Google")]
        for kind in ["calendar", "list"] {
            XCTAssertThrowsError(try CalendarRecord.pick("Work (iCloud)", from: pair, kind: kind)) { error in
                XCTAssertEqual(error as? ToolFailure, ToolFailure(
                    "2 \(kind)s match Work (iCloud): Work (iCloud), id c1; Work (iCloud) (Google), id c2. Name one by its id",
                    status: ToolReply.usage))
            }
            XCTAssertEqual(try CalendarRecord.pick("c1", from: pair, kind: kind).id, "c1")
            XCTAssertEqual(try CalendarRecord.pick("c2", from: pair, kind: kind).id, "c2")
            XCTAssertEqual(try CalendarRecord.pick("work (icloud) (google)", from: pair, kind: kind).id, "c2")
            XCTAssertEqual(try CalendarRecord.pick("Work", from: pair, kind: kind).id, "c1")
        }
    }

    /// Codex on #214: a record's line breaks never split its line.
    func testARecordWithLineBreaksIsStillOneLine() async {
        let store = Reminders()
        let reminders = RemindersTool(store: store, authorizer: Permission(), broker: PermissionBroker())
        let added = await reminders.run(["add", "Milk\nEggs\r\nBread", "--notes", "two\nlines"])
        XCTAssertEqual(added.text, "added: r1 | Milk Eggs Bread | Home | no due date | notes: two lines\n")
        let listed = await reminders.run(["--all"])
        XCTAssertEqual(listed.text, "r1 | Milk Eggs Bread | Home | no due date | notes: two lines\n")
        let events = Events()
        let calendar = CalendarTool(store: events, authorizer: Permission("Calendars"), broker: PermissionBroker())
        let event = await calendar.run(["add", "Dinner\nat Helen's", "--start", "2026-09-29", "--end", "2026-09-29", "--location", "12 High St\nLondon"])
        XCTAssertEqual(event.text, "added: e1 | Dinner at Helen's | all day 2026-09-29 | Home | at 12 High St London\n")
    }

    // MARK: The real stores, on the simulator

    /// Codex on #214: EventKit's own store, not a fake. An all-day event given one day is saved as
    /// that one day (EventKit ends it on the day's last second), is said as that day, and comes
    /// back as midnight to the midnight after — the interval the tool gave it — both from `add`
    /// and from `events`. The simulator's calendar access is granted before the suite
    /// (`xcrun simctl privacy <udid> grant calendar zone.hexagon.topo`, as the PR check does).
    func testEventKitKeepsAnAllDayEventToItsDays() async throws {
        XCTAssertEqual(EKEventStore.authorizationStatus(for: .event), .fullAccess,
                       "grant the simulator's calendar access first: xcrun simctl privacy <udid> grant calendar zone.hexagon.topo")
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return }
        let raw = EKEventStore()
        let store = EventKitStore()
        let tool = CalendarTool(store: store, authorizer: Permission("Calendars"), broker: PermissionBroker())
        let calendars = try await store.calendars()
        let target = try XCTUnwrap(calendars.first { $0.id == raw.defaultCalendarForNewEvents?.calendarIdentifier })
        let title = "Topo test \(UUID().uuidString.prefix(8))"
        let added = await tool.run(["add", title, "--start", "2026-09-29", "--end", "2026-09-29", "--calendar", target.id])
        XCTAssertEqual(added.status, ToolReply.ok, added.text)
        XCTAssertTrue(added.text.contains("| \(title) | all day 2026-09-29 | \(target.title)"), added.text)
        let days = Calendar.current
        let first = try XCTUnwrap(ToolDates.read("2026-09-29")).date
        let after = try XCTUnwrap(days.date(byAdding: .day, value: 1, to: first))
        let found = try await store.events(from: first.addingTimeInterval(-86400), to: after.addingTimeInterval(86400), calendar: target.id)
            .filter { $0.title == title }
        let record = try XCTUnwrap(found.first)
        addTeardownBlock {
            let cleanup = EKEventStore()
            if let event = cleanup.calendarItem(withIdentifier: record.id) as? EKEvent { try? cleanup.remove(event, span: .thisEvent, commit: true) }
        }
        XCTAssertEqual(found.count, 1)
        XCTAssertTrue(record.allDay)
        XCTAssertEqual(record.start, first)
        XCTAssertEqual(record.end, after)
        let saved = try XCTUnwrap(EKEventStore().calendarItem(withIdentifier: record.id) as? EKEvent)
        XCTAssertTrue(days.isDate(saved.endDate, inSameDayAs: first), "EventKit holds it as ending \(saved.endDate!)")
        let listed = await tool.run(["--from", "2026-09-28", "--to", "2026-10-01", "--calendar", target.id])
        let line = try XCTUnwrap(listed.text.split(separator: "\n").first { $0.contains(title) })
        XCTAssertTrue(line.hasSuffix("| \(title) | all day 2026-09-29 | \(target.title)"), String(line))
    }

    /// Codex on #214: Contacts' own store finds a person by a phone number and by an email
    /// address. The contact is written by the test itself (the tool writes nothing) into the
    /// store's default container, confirmed by id through `show`, and removed after. Access is
    /// granted as for the calendar (`xcrun simctl privacy <udid> grant contacts zone.hexagon.topo`).
    /// The name is letters alone, so its search goes to Contacts' name matcher: a hex tag with seven
    /// digits made `Person<tag>` a phone number to `ContactStoreDirectory.match(for:)`, and it was
    /// never found. The name search comes last and is retried for up to five seconds, in case
    /// Contacts' name index lags the save.
    func testContactsFindsAPersonByNumberAndByAddress() async throws {
        XCTAssertEqual(CNContactStore.authorizationStatus(for: .contacts), .authorized,
                       "grant the simulator's contacts access first: xcrun simctl privacy <udid> grant contacts zone.hexagon.topo")
        guard CNContactStore.authorizationStatus(for: .contacts) == .authorized else { return }
        let tag = String((0..<8).map { _ in "abcdefghijklmnopqrstuvwxyz".randomElement()! })
        XCTAssertEqual(ContactStoreDirectory.match(for: "Person\(tag)"), .name, "Person\(tag) is not searched for as a name")
        guard ContactStoreDirectory.match(for: "Person\(tag)") == .name else { return }
        let person = CNMutableContact()
        person.givenName = "Topotest"
        person.familyName = "Person\(tag)"
        person.phoneNumbers = [CNLabeledValue(label: CNLabelPhoneNumberMobile, value: CNPhoneNumber(stringValue: "+44 7700 900123"))]
        person.emailAddresses = [CNLabeledValue(label: CNLabelHome, value: "topotest-\(tag)@example.com" as NSString)]
        let contacts = CNContactStore()
        let container = contacts.defaultContainerIdentifier()
        let save = CNSaveRequest()
        save.add(person, toContainerWithIdentifier: container)
        try contacts.execute(save)
        let id = person.identifier
        addTeardownBlock {
            let contacts = CNContactStore()
            guard let saved = try? contacts.unifiedContact(withIdentifier: id, keysToFetch: []).mutableCopy() as? CNMutableContact else { return }
            let remove = CNSaveRequest()
            remove.delete(saved)
            try? contacts.execute(remove)
        }
        let tool = ContactsTool(directory: ContactStoreDirectory(), authorizer: Permission("Contacts"), broker: PermissionBroker())
        let shown = await tool.run(["show", id])
        XCTAssertEqual(shown.status, ToolReply.ok, "the contact saved into \(container) is not there to show: \(shown.text)")
        XCTAssertTrue(shown.text.hasPrefix("name: Topotest Person\(tag)\n"), shown.text)
        XCTAssertTrue(shown.text.contains("email: "), shown.text)
        XCTAssertTrue(shown.text.contains("topotest-\(tag)@example.com"), shown.text)
        for query in ["+44 7700 900123", "+447700900123", "topotest-\(tag)@example.com"] {
            let reply = await tool.run(["search", query])
            XCTAssertEqual(reply.status, ToolReply.ok, "\(query): \(reply.text)")
            XCTAssertTrue(reply.text.contains("\(id) | Topotest Person\(tag) | "), "\(query): \(reply.text)")
        }
        var byName = await tool.run(["search", "Person\(tag)"])
        for _ in 0..<25 where !byName.text.contains(id) {
            try await Task.sleep(for: .milliseconds(200))
            byName = await tool.run(["search", "Person\(tag)"])
        }
        XCTAssertEqual(byName.status, ToolReply.ok, byName.text)
        XCTAssertTrue(byName.text.contains("\(id) | Topotest Person\(tag) | "), "Person\(tag), after five seconds: \(byName.text)")
    }
}

/// An object bound as a task-local, and whether anything still holds it.
private final class Watched: @unchecked Sendable {
    final class Object: Sendable {}
    @TaskLocal static var held: Object?
    var object: Object? = Object()
    private weak var weakObject: Object?
    init() { weakObject = object }
    var alive: Bool { weakObject != nil }
}
