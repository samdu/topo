// The phone's and the hub's: the watch and the television compile this folder too and link no tool service.
#if canImport(TopoTools)
import CoreLocation
import EventKit
import Foundation
import TopoCore
import TopoTools

// MARK: - Calendars and lists

/// A calendar or a reminder list, and the account it is in. Two accounts can each have one called
/// Work, so a name alone does not always say which.
struct CalendarRecord: Sendable, Equatable {
    var id: String
    var title: String
    var account: String

    /// How a person names it when its title alone is not enough: `Work (iCloud)`.
    var qualified: String { "\(title) (\(account))" }

    /// The line `topo reminders lists` and `topo calendar calendars` give it.
    var line: String { PhoneTool.line([id, qualified]) }

    /// The one `name` means, read every way it can be: an id, a title with its account
    /// (`Work (iCloud)`), or a title. Only one record matching saves; a name that fits more than
    /// one — two share a title, or one's title is another's `Title (account)` — is a usage error
    /// listing each with its id, so a record is never saved into whichever one comes first.
    static func pick(_ name: String, from records: [CalendarRecord], kind: String) throws -> CalendarRecord {
        let same = { (a: String, b: String) in a.compare(b, options: [.caseInsensitive]) == .orderedSame }
        let matches = records.filter { $0.id == name || same($0.qualified, name) || same($0.title, name) }
        if matches.count == 1 { return matches[0] }
        if matches.isEmpty {
            throw ToolFailure("no \(kind) called \(name); there are \(records.map(\.qualified).joined(separator: ", "))")
        }
        throw ToolFailure("\(matches.count) \(kind)s match \(name): \(matches.map { "\($0.qualified), id \($0.id)" }.joined(separator: "; ")). "
            + "Name one by its id", status: ToolReply.usage)
    }
}

/// What `topo calendar show` and `topo reminders show` read of one item beyond its line. Every
/// field is in words already, so a suite's fake says them as EventKit's store does.
struct ItemDetail: Sendable, Equatable {
    var notes: String?
    var link: String?
    /// A line for each rule the item repeats by: `every month on the 2nd Tuesday, 12 times`.
    var repeats: [String] = []
    /// A line for each alarm: `15m before`, `at 2026-09-27T09:00:00-07:00`.
    var alarms: [String] = []
    /// An event's alone.
    var status: String?
    var availability: String?
    var organizer: String?
    var attendees: [String] = []
    /// A reminder's alone.
    var starts: String?
    var priority: String?
    var completed: Date?

    /// The lines `show` writes after the item's own, each field's line breaks said as spaces.
    var lines: [String] {
        var lines: [String] = []
        if let status { lines.append("status: \(status)") }
        if let availability { lines.append("shows as: \(availability)") }
        if let starts { lines.append("starts: \(starts)") }
        if let priority { lines.append("priority: \(priority)") }
        if let completed { lines.append("completed: \(ToolDates.write(completed))") }
        if let link { lines.append("link: \(link)") }
        if let organizer { lines.append("organizer: \(organizer)") }
        lines += attendees.map { "attendee: \($0)" }
        lines += repeats.map { "repeats: \($0)" }
        lines += alarms.map { "alarm: \($0)" }
        if let notes, !notes.isEmpty { lines.append("notes: \(notes)") }
        return lines.map(PhoneTool.flat)
    }
}

// MARK: - Reminders

struct ReminderRecord: Sendable, Equatable {
    var id: String
    var title: String
    var list: String
    var due: ToolDates.Reading?
    var done: Bool
    var notes: String?
    /// The due date as the reminder holds it, for a line that has to read the same wherever the
    /// device is: a day, a wall-clock minute where the reminder names no time zone, a moment in
    /// UTC where it names one.
    var dueHeld: String? = nil
}

/// A listing made to be an inbox source (`docs/hub.md`, *The inbox*), which keeps a hash of each
/// line and tells the new ones: every line reads the same at every run for an item that has not
/// changed, whatever the device's time zone, and the whole fits what a source may print.
enum WatchListing {
    /// Under `InboxService.outputLimit` (64,000 bytes), past which a source is ended and tells nothing.
    static let budget = 48_000
    /// A field's most characters, which keeps a line under `InboxService.lineLimit` (600).
    static let field = 120

    static func cut(_ text: String) -> String { String(PhoneTool.flat(text).prefix(field)) }

    /// The lines until the next would pass the budget, then `more`, which is the same words
    /// whatever was left out, so it is told once.
    static func lines(_ lines: [String], none: String, more: String) -> String {
        var kept = fitting(lines, bytes: budget - more.utf8.count - 1)
        if kept.count < lines.count { kept.append(more) }
        return PhoneTool.lines(kept, none: none)
    }

    /// The lines from the first until the next, with its line break, would pass `bytes`.
    static func fitting(_ lines: [String], bytes budget: Int) -> [String] {
        var kept: [String] = []
        var bytes = 0
        for line in lines {
            let size = line.utf8.count + 1
            guard bytes + size <= budget else { break }
            kept.append(line)
            bytes += size
        }
        return kept
    }

    static let utc = TimeZone(identifier: "UTC")!
}

/// The person's reminders, as `topo reminders` reaches them: EventKit on the phone and on the Mac's hub
/// (`EventKitStore`), a fake in the suites.
protocol ReminderStore: Sendable {
    func lists() async throws -> [CalendarRecord]
    /// Incomplete ones unless `done`, then completed ones; in one list when named.
    func reminders(list: String?, done: Bool) async throws -> [ReminderRecord]
    func add(title: String, list: String?, due: ToolDates.Reading?, notes: String?) async throws -> ReminderRecord
    /// Marks one complete: the one mutation of an existing record any tool makes.
    func complete(id: String) async throws -> ReminderRecord
    /// One reminder and what `show` reads of it, or nil when no reminder has that id.
    func reminder(id: String) async throws -> (reminder: ReminderRecord, detail: ItemDetail)?
}

/// `topo reminders`: the person's reminders — read, added, and marked done. Nothing is deleted or
/// edited.
struct RemindersTool: Tool {
    let store: any ReminderStore
    let authorizer: any Authorizer
    let broker: PermissionBroker

    let name = "reminders"
    let summary = "the person's reminders: list them, show one, add one, mark one done"
    let usage = """
    topo reminders                      the reminders not yet done that have a due date, soonest first, one a line,
                                        id first, 24 KB of them at most; then, when there are any, a line counting
                                        the later ones left out and a line counting the ones with no due date
    topo reminders --all                every reminder not yet done, the ones with no due date last
    topo reminders --watch [--list NAME]
                                        the same reminders as a line each that stays the same until its title,
                                        list or due date changes: id, title, list, due date (a moment in UTC
                                        where the reminder names a time zone), no notes, 48 KB at most. For an
                                        inbox source
    topo reminders [--list NAME] [--due-before DATE] [--done]
                                        one list's, the ones due before DATE, or (--done) the ones done: each
                                        whole, with no due date included unless --due-before is given
    topo reminders lists                the lists, id first, each with its account: --list takes the id,
                                        or Work (iCloud) or Work when that names only one
    topo reminders add TITLE [--list NAME] [--due DATE] [--notes TEXT]
                                        add one (to the default list unless --list names one)
    topo reminders done ID              mark one done
    topo reminders show ID              one reminder, a field a line: when it starts, its link, priority,
                                        when it repeats, its alarms and its notes whole

    DATE is 2026-09-27 (a day), 2026-09-27T14:30 (this device's time zone) or 2026-09-27T14:30:00-07:00.
    """

    enum Call: Equatable {
        /// `undated` false leaves out the ones with no due date and counts them on a last line:
        /// the call with nothing after it, which is the one that has to fit a screen.
        case reminders(list: String?, before: Date?, done: Bool, undated: Bool)
        case watch(list: String?)
        case lists
        case add(title: String, list: String?, due: ToolDates.Reading?, notes: String?)
        case done(id: String)
        case show(id: String)
    }

    func run(_ arguments: [String]) async -> ToolReply {
        await PhoneTool.run(authorizer, broker: broker, usage: usage, parse: { try parse(arguments) }) { call in
            switch call {
            case let .reminders(list, before, done, undated):
                var records = try await store.reminders(list: list, done: done)
                if let before {
                    records = records.filter { ($0.due?.date).map { $0 < before } ?? false }
                }
                records.sort { ($0.due?.date ?? .distantFuture, $0.title) < ($1.due?.date ?? .distantFuture, $1.title) }
                guard !undated else { return .ok(PhoneTool.lines(records.map(Self.line), none: "no reminders")) }
                let dated = records.filter { $0.due != nil }
                return .ok(Self.bare(dated.map(Self.line), undated: records.count - dated.count))
            case let .watch(list):
                // By what the line says and not by the moment, which for a reminder with no time
                // zone moves with the device: the cut then falls in the same place wherever it is.
                let records = try await store.reminders(list: list, done: false)
                    .sorted { Self.watchOrder($0) < Self.watchOrder($1) }
                return .ok(WatchListing.lines(records.map(Self.watched), none: "no reminders",
                                              more: "more reminders than a source may print: the rest are not watched — topo reminders --watch --list NAME watches one list"))
            case .lists:
                return .ok(PhoneTool.lines(try await store.lists().map(\.line), none: "no lists"))
            case let .add(title, list, due, notes):
                return .ok("added: " + Self.line(try await store.add(title: title, list: list, due: due, notes: notes)) + "\n")
            case let .done(id):
                return .ok("done: " + Self.line(try await store.complete(id: id)) + "\n")
            case let .show(id):
                guard let found = try await store.reminder(id: id) else { throw ToolFailure("no reminder with the id \(id)") }
                return .ok(Self.shown(found.reminder, found.detail).joined(separator: "\n") + "\n")
            }
        }
    }

    /// The call the arguments make, or why they make none: nothing here needs the permission.
    func parse(_ arguments: [String]) throws -> Call {
        let parsed = try Arguments(arguments, options: ["list", "due-before", "due", "notes"], flags: ["done", "all", "watch"])
        switch parsed.words.first {
        case nil, "list":
            guard parsed.words.count <= 1 else { throw Misuse("reminders takes no \(parsed.words[1])") }
            if parsed.flags.contains("watch") {
                try parsed.only(["list", "watch"], for: "reminders --watch")
                return .watch(list: parsed.options["list"])
            }
            try parsed.only(["list", "due-before", "done", "all"], for: "reminders")
            // Anything that says which part is wanted is answered whole; only the bare call is cut.
            let whole = !parsed.options.isEmpty || !parsed.flags.isEmpty
            return .reminders(list: parsed.options["list"], before: try PhoneTool.date(parsed.options["due-before"], "--due-before")?.date,
                              done: parsed.flags.contains("done"), undated: whole)
        case "lists":
            guard parsed.words.count == 1 else { throw Misuse("reminders lists takes no \(parsed.words[1])") }
            try parsed.only([], for: "reminders lists")
            return .lists
        case "add":
            guard parsed.words.count == 2, !parsed.words[1].isEmpty else { throw Misuse("reminders add takes one title") }
            try parsed.only(["list", "due", "notes"], for: "reminders add")
            return .add(title: parsed.words[1], list: parsed.options["list"], due: try PhoneTool.date(parsed.options["due"], "--due"),
                        notes: parsed.options["notes"])
        case "done":
            guard parsed.words.count == 2 else { throw Misuse("reminders done takes one id") }
            try parsed.only([], for: "reminders done")
            return .done(id: parsed.words[1])
        case "show":
            guard parsed.words.count == 2 else { throw Misuse("reminders show takes one id") }
            try parsed.only([], for: "reminders show")
            return .show(id: parsed.words[1])
        case let other?:
            throw Misuse("reminders: no \(other)")
        }
    }

    /// What `topo reminders show` answers: a field a line, the notes last and whole.
    static func shown(_ record: ReminderRecord, _ detail: ItemDetail) -> [String] {
        var more = detail
        more.notes = record.notes ?? detail.notes
        let own = ["title: \(record.title)", "list: \(record.list)", due(record.due), record.done ? "done" : "not done"]
        return own.map(PhoneTool.flat) + more.lines
    }

    static func line(_ record: ReminderRecord) -> String {
        PhoneTool.line([record.id, record.title, record.list, due(record.due), record.done ? "done" : nil,
                        record.notes.map { "notes: " + $0.replacingOccurrences(of: "\n", with: " ") }])
    }

    static func watched(_ record: ReminderRecord) -> String {
        let due = watchedDue(record).map { "due " + $0 }
        return PhoneTool.line([record.id, WatchListing.cut(record.title), WatchListing.cut(record.list), due ?? "no due date"])
    }

    static func watchedDue(_ record: ReminderRecord) -> String? {
        record.due.map { record.dueHeld ?? ($0.hasTime ? ToolDates.write($0.date, in: WatchListing.utc) : ToolDates.day($0.date)) }
    }

    /// The watched listing's order: the dated first by their written due date, then the rest, by id.
    static func watchOrder(_ record: ReminderRecord) -> (Int, String, String) {
        let due = watchedDue(record)
        return (due == nil ? 1 : 0, due ?? "", record.id)
    }

    /// The most the call with nothing after it answers, in bytes, and the room kept in that for
    /// its two counting lines: under the size at which Claude Code hands the mind a file instead
    /// of the answer.
    static let budget = 24 * 1024
    static let countingRoom = 256

    /// The bare call's answer: the dated lines whole, soonest first, until the next would pass the
    /// budget; a line counting the later ones that left out; and a line counting the ones with no
    /// due date. Each counting line is there only when it has something to count.
    static func bare(_ dated: [String], undated: Int) -> String {
        let kept = WatchListing.fitting(dated, bytes: budget - countingRoom)
        var lines = kept
        if kept.count < dated.count {
            lines.append("… \(dated.count - kept.count) more due later, cut at 24 KB — topo reminders --due-before DATE lists the ones due before a day")
        }
        if undated > 0 {
            lines.append("\(dated.isEmpty ? "" : "and ")\(undated) with no due date — topo reminders --all lists them")
        }
        return PhoneTool.lines(lines, none: "no reminders")
    }

    static func due(_ due: ToolDates.Reading?) -> String {
        guard let due else { return "no due date" }
        return "due " + (due.hasTime ? ToolDates.write(due.date) : ToolDates.day(due.date))
    }
}

// MARK: - Calendar

struct EventRecord: Sendable, Equatable {
    var id: String
    var title: String
    var calendar: String
    var start: Date
    var end: Date
    var allDay: Bool
    var location: String?
}

protocol EventStore: Sendable {
    func calendars() async throws -> [CalendarRecord]
    func events(from: Date, to: Date, calendar: String?) async throws -> [EventRecord]
    /// An all-day event's `start` is its first day's midnight and its `end` the midnight after its
    /// last day.
    func add(title: String, start: ToolDates.Reading, end: ToolDates.Reading, allDay: Bool, calendar: String?,
             location: String?, notes: String?) async throws -> EventRecord
    /// One event and what `show` reads of it, or nil when no event has that id. An event that
    /// repeats is the occurrence EventKit gives for the id, which is the first of its series.
    func event(id: String) async throws -> (event: EventRecord, detail: ItemDetail)?
}

/// `topo calendar`: the person's calendar — read, and added to. Nothing is deleted or edited.
struct CalendarTool: Tool {
    let store: any EventStore
    let authorizer: any Authorizer
    let broker: PermissionBroker
    var now: @Sendable () -> Date = { Date() }

    let name = "calendar"
    let summary = "the person's calendar: the events in a span, one event whole, the calendars, add an event"
    let usage = """
    topo calendar [--from DATE] [--to DATE] [--calendar NAME]
                                        the events from --from (now) to --to (a week later, a year at most), one a line, id first
    topo calendar --watch [--from DATE] [--to DATE] [--calendar NAME]
                                        the same events as a line each that stays the same until its title, time
                                        or calendar changes: id, title, time in UTC (an all-day event's days),
                                        calendar, no location, 48 KB at most. For an inbox source
    topo calendar calendars             the calendars, id first, each with its account: --calendar takes the id,
                                        or Work (iCloud) or Work when that names only one
    topo calendar add TITLE --start DATE --end DATE [--all-day] [--calendar NAME] [--location TEXT] [--notes TEXT]
                                        add one (to the default calendar unless --calendar names one)
    topo calendar show ID               one event, a field a line: who is invited and what each answered,
                                        its link, when it repeats, its alarms and its notes whole. An event
                                        that repeats is shown as its first occurrence

    DATE is 2026-09-27 (a day), 2026-09-27T14:30 (this device's time zone) or 2026-09-27T14:30:00-07:00.
    An all-day event (both DATEs days, or --all-day) runs from --start's day through --end's day:
    --start 2026-09-29 --end 2026-09-29 is the one day.
    """

    enum Call: Equatable {
        case events(from: Date, to: Date, calendar: String?)
        case watch(from: Date, to: Date, calendar: String?)
        case calendars
        /// An all-day event's `start` is its first day's midnight and its `end` the midnight after
        /// its last day.
        case add(title: String, start: ToolDates.Reading, end: ToolDates.Reading, allDay: Bool, calendar: String?,
                 location: String?, notes: String?)
        case show(id: String)
    }

    func run(_ arguments: [String]) async -> ToolReply {
        await PhoneTool.run(authorizer, broker: broker, usage: usage, parse: { try parse(arguments) }) { call in
            switch call {
            case let .events(from, to, calendar):
                let events = try await store.events(from: from, to: to, calendar: calendar)
                    .sorted { ($0.start, $0.title) < ($1.start, $1.title) }
                return .ok(PhoneTool.lines(events.map(Self.line), none: "no events"))
            case let .watch(from, to, calendar):
                // By what the line says: an all-day event's first moment moves with the device.
                let events = try await store.events(from: from, to: to, calendar: calendar)
                    .sorted { Self.watchOrder($0) < Self.watchOrder($1) }
                return .ok(WatchListing.lines(events.map(Self.watched), none: "no events",
                                              more: "more events than a source may print: the rest are not watched — a nearer --to or --calendar NAME watches fewer"))
            case .calendars:
                return .ok(PhoneTool.lines(try await store.calendars().map(\.line), none: "no calendars"))
            case let .add(title, start, end, allDay, calendar, location, notes):
                let record = try await store.add(title: title, start: start, end: end, allDay: allDay, calendar: calendar,
                                                 location: location, notes: notes)
                return .ok("added: " + Self.line(record) + "\n")
            case let .show(id):
                guard let found = try await store.event(id: id) else { throw ToolFailure("no event with the id \(id)") }
                return .ok(Self.shown(found.event, found.detail).joined(separator: "\n") + "\n")
            }
        }
    }

    /// The call the arguments make, or why they make none: nothing here needs the permission.
    func parse(_ arguments: [String]) throws -> Call {
        let parsed = try Arguments(arguments, options: ["from", "to", "calendar", "start", "end", "location", "notes"],
                                   flags: ["all-day", "watch"])
        let days = Calendar.current
        switch parsed.words.first {
        case nil, "events":
            guard parsed.words.count <= 1 else { throw Misuse("calendar takes no \(parsed.words[1])") }
            let watch = parsed.flags.contains("watch")
            try parsed.only(watch ? ["from", "to", "calendar", "watch"] : ["from", "to", "calendar"], for: "calendar")
            let from = try PhoneTool.date(parsed.options["from"], "--from")?.date ?? now()
            let to = try PhoneTool.date(parsed.options["to"], "--to")?.date ?? from.addingTimeInterval(7 * 86400)
            guard to > from else { throw ToolFailure("--to has to be after --from", status: ToolReply.usage) }
            // A calendar year, leap day and all: 2026-01-01 to 2027-01-01 and no further.
            guard let limit = days.date(byAdding: .year, value: 1, to: from), to <= limit else {
                throw ToolFailure("a span of at most a year, please", status: ToolReply.usage)
            }
            return watch ? .watch(from: from, to: to, calendar: parsed.options["calendar"])
                : .events(from: from, to: to, calendar: parsed.options["calendar"])
        case "calendars":
            guard parsed.words.count == 1 else { throw Misuse("calendar calendars takes no \(parsed.words[1])") }
            try parsed.only([], for: "calendar calendars")
            return .calendars
        case "add":
            guard parsed.words.count == 2, !parsed.words[1].isEmpty else { throw Misuse("calendar add takes one title") }
            try parsed.only(["start", "end", "all-day", "calendar", "location", "notes"], for: "calendar add")
            guard let start = try PhoneTool.date(parsed.options["start"], "--start"),
                  let end = try PhoneTool.date(parsed.options["end"], "--end") else {
                throw Misuse("calendar add needs --start and --end")
            }
            let title = parsed.words[1], calendar = parsed.options["calendar"]
            let location = parsed.options["location"], notes = parsed.options["notes"]
            if parsed.flags.contains("all-day") || (!start.hasTime && !end.hasTime) {
                return try Self.allDay(title, start, end, calendar, location, notes)
            }
            guard end.date >= start.date else { throw ToolFailure("--end is before --start", status: ToolReply.usage) }
            return .add(title: title, start: start, end: end, allDay: false, calendar: calendar, location: location, notes: notes)
        case "show":
            guard parsed.words.count == 2 else { throw Misuse("calendar show takes one id") }
            try parsed.only([], for: "calendar show")
            return .show(id: parsed.words[1])
        case let other?:
            throw Misuse("calendar: no \(other)")
        }
    }

    /// From `start`'s day through `end`'s, as midnight to the midnight after the last day.
    private static func allDay(_ title: String, _ start: ToolDates.Reading, _ end: ToolDates.Reading, _ calendar: String?,
                               _ location: String?, _ notes: String?) throws -> Call {
        let days = Calendar.current
        let first = days.startOfDay(for: start.date), last = days.startOfDay(for: end.date)
        guard last >= first else { throw ToolFailure("--end's day is before --start's", status: ToolReply.usage) }
        guard let after = days.date(byAdding: .day, value: 1, to: last) else {
            throw ToolFailure("no day after \(ToolDates.day(last))", status: ToolReply.usage)
        }
        return .add(title: title, start: ToolDates.Reading(date: first, hasTime: false), end: ToolDates.Reading(date: after, hasTime: false),
                    allDay: true, calendar: calendar, location: location, notes: notes)
    }

    /// When an event is, as its line says it.
    static func when(_ event: EventRecord) -> String {
        event.allDay
            ? "all day " + ToolDates.day(event.start) + (Calendar.current.isDate(event.start, inSameDayAs: event.end.addingTimeInterval(-1)) ? "" : " to " + ToolDates.day(event.end.addingTimeInterval(-1)))
            : ToolDates.write(event.start) + " to " + ToolDates.write(event.end)
    }

    static func line(_ event: EventRecord) -> String {
        PhoneTool.line([event.id, event.title, when(event), event.calendar, event.location.map { "at " + $0 }])
    }

    /// What `topo calendar show` answers: a field a line, the notes last and whole. The time of an
    /// event that repeats is its series' first, and is said as that.
    static func shown(_ event: EventRecord, _ detail: ItemDetail) -> [String] {
        var own = ["title: \(event.title)", (detail.repeats.isEmpty ? "when: " : "first: ") + when(event), "calendar: \(event.calendar)"]
        if let location = event.location, !location.isEmpty { own.append("location: \(location)") }
        return own.map(PhoneTool.flat) + detail.lines
    }

    /// An all-day event's days are the device's own, as EventKit hands a day that belongs to no
    /// time zone; a timed event's moments are written in UTC.
    static func watched(_ event: EventRecord) -> String {
        let when = event.allDay
            ? "all day " + ToolDates.day(event.start) + (Calendar.current.isDate(event.start, inSameDayAs: event.end.addingTimeInterval(-1)) ? "" : " to " + ToolDates.day(event.end.addingTimeInterval(-1)))
            : ToolDates.write(event.start, in: WatchListing.utc) + " to " + ToolDates.write(event.end, in: WatchListing.utc)
        return PhoneTool.line([event.id, WatchListing.cut(event.title), when, WatchListing.cut(event.calendar)])
    }

    /// The watched listing's order: by the written start (an all-day event's day, a timed one's
    /// moment in UTC), then by id.
    static func watchOrder(_ event: EventRecord) -> (String, String) {
        (event.allDay ? ToolDates.day(event.start) : ToolDates.write(event.start, in: WatchListing.utc), event.id)
    }
}

// MARK: - EventKit

/// Reminders or Calendars, as EventKit stands them: only full access is access, since every tool
/// reads; write-only is a refusal.
struct EventKitAuthorizer: Authorizer {
    let entity: EKEntityType
    let store: EventKitStore

    var name: String { entity == .reminder ? "Reminders" : "Calendars" }

    func access() async -> Access {
        switch EKEventStore.authorizationStatus(for: entity) {
        case .fullAccess: .granted
        case .notDetermined: .undetermined
        case .restricted: .restricted
        default: .denied
        }
    }

    func request() async -> Bool {
        await store.requestFullAccess(to: entity)
    }
}

/// The one `EKEventStore`, which both tools share, reachable only through `Confined`: its fetches
/// and saves block, so they run on a queue of their own, never the cooperative pool, and a save
/// whose call was cancelled at the service's bound is not made.
final class EventKitStore: ReminderStore, EventStore, Sendable {
    private let confined = Confined(EKEventStore(), label: "zone.hexagon.topo.eventkit")

    func requestFullAccess(to entity: EKEntityType) async -> Bool {
        await withCheckedContinuation { continuation in
            confined.async { store in
                let answer: @Sendable (Bool, (any Error)?) -> Void = { granted, _ in continuation.resume(returning: granted) }
                if entity == .reminder {
                    store.requestFullAccessToReminders(completion: answer)
                } else {
                    store.requestFullAccessToEvents(completion: answer)
                }
            }
        }
    }

    private static func calendar(named name: String?, for entity: EKEntityType, in store: EKEventStore) throws -> EKCalendar {
        let calendars = store.calendars(for: entity)
        if let name {
            let chosen = try CalendarRecord.pick(name, from: calendars.map { (calendar: EKCalendar) in Self.record(calendar) }, kind: entity == .reminder ? "list" : "calendar")
            guard let found = calendars.first(where: { $0.calendarIdentifier == chosen.id }) else {
                throw ToolFailure("no \(entity == .reminder ? "list" : "calendar") with the id \(chosen.id)")
            }
            return found
        }
        let fallback = entity == .reminder ? store.defaultCalendarForNewReminders() : store.defaultCalendarForNewEvents
        guard let fallback else { throw ToolFailure("this device has no default \(entity == .reminder ? "list" : "calendar")") }
        return fallback
    }

    static func record(_ calendar: EKCalendar) -> CalendarRecord {
        CalendarRecord(id: calendar.calendarIdentifier, title: calendar.title, account: calendar.source?.title ?? "")
    }

    private static func records(_ calendars: [EKCalendar]) -> [CalendarRecord] {
        calendars.map { (calendar: EKCalendar) in Self.record(calendar) }.sorted { ($0.title, $0.account) < ($1.title, $1.account) }
    }

    // Reminders

    func lists() async throws -> [CalendarRecord] {
        try await confined.run { store, _ in Self.records(store.calendars(for: .reminder)) }
    }

    func reminders(list: String?, done: Bool) async throws -> [ReminderRecord] {
        try await withCheckedThrowingContinuation { continuation in
            confined.async { store in
                do {
                    let calendars = try list.map { [try Self.calendar(named: $0, for: .reminder, in: store)] }
                    let predicate = done
                        ? store.predicateForCompletedReminders(withCompletionDateStarting: nil, ending: nil, calendars: calendars)
                        : store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: calendars)
                    store.fetchReminders(matching: predicate) { reminders in
                        continuation.resume(returning: (reminders ?? []).map(Self.record))
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func add(title: String, list: String?, due: ToolDates.Reading?, notes: String?) async throws -> ReminderRecord {
        try await confined.run { store, cancellation in
            let reminder = EKReminder(eventStore: store)
            reminder.title = title
            reminder.calendar = try Self.calendar(named: list, for: .reminder, in: store)
            reminder.notes = notes
            if let due {
                let units: Set<Calendar.Component> = due.hasTime ? [.year, .month, .day, .hour, .minute, .timeZone] : [.year, .month, .day]
                reminder.dueDateComponents = Calendar(identifier: .gregorian).dateComponents(units, from: due.date)
            }
            try cancellation.check()
            try store.save(reminder, commit: true)
            return Self.record(reminder)
        }
    }

    func complete(id: String) async throws -> ReminderRecord {
        try await confined.run { store, cancellation in
            guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder else {
                throw ToolFailure("no reminder with the id \(id)")
            }
            reminder.isCompleted = true
            try cancellation.check()
            try store.save(reminder, commit: true)
            return Self.record(reminder)
        }
    }

    func reminder(id: String) async throws -> (reminder: ReminderRecord, detail: ItemDetail)? {
        try await confined.run { store, _ in
            guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder else { return nil }
            var detail = Self.detail(reminder)
            detail.starts = reminder.startDateComponents.flatMap(Self.day)
            detail.priority = Self.priority(reminder.priority)
            detail.completed = reminder.completionDate
            return (reminder: Self.record(reminder), detail: detail)
        }
    }

    static func record(_ reminder: EKReminder) -> ReminderRecord {
        var due: ToolDates.Reading?
        var held: String?
        if let components = reminder.dueDateComponents, let date = Self.date(components) {
            due = ToolDates.Reading(date: date, hasTime: components.hour != nil)
            held = Self.held(components, at: date) ?? ToolDates.write(date, in: WatchListing.utc)
        }
        return ReminderRecord(id: reminder.calendarItemIdentifier, title: reminder.title ?? "", list: reminder.calendar?.title ?? "",
                              due: due, done: reminder.isCompleted, notes: reminder.notes, dueHeld: held)
    }

    /// The moment a reminder's components name. They are the Gregorian calendar's, whatever the
    /// device's own is. A day with no time is that day wherever the device is, so a time zone held
    /// beside one is left out: read in it, the day can be another here.
    static func date(_ components: DateComponents) -> Date? {
        Calendar(identifier: .gregorian).date(from: components.hour == nil
            ? DateComponents(year: components.year, month: components.month, day: components.day) : components)
    }

    /// A reminder's day, with its time where it has one.
    static func day(_ components: DateComponents) -> String? {
        guard let date = Self.date(components) else { return nil }
        return components.hour == nil ? ToolDates.day(date) : ToolDates.write(date)
    }

    /// `ReminderRecord.dueHeld`: the components as they are held where they name no time zone,
    /// which is the same day and minute wherever the device is, and the moment in UTC where they do.
    static func held(_ components: DateComponents, at date: Date) -> String? {
        guard let year = components.year, let month = components.month, let day = components.day else { return nil }
        guard let hour = components.hour else { return String(format: "%04d-%02d-%02d", year, month, day) }
        guard components.timeZone == nil else { return ToolDates.write(date, in: WatchListing.utc) }
        return String(format: "%04d-%02d-%02dT%02d:%02d", year, month, day, hour, components.minute ?? 0)
    }

    // Calendar

    func calendars() async throws -> [CalendarRecord] {
        try await confined.run { store, _ in Self.records(store.calendars(for: .event)) }
    }

    func events(from: Date, to: Date, calendar: String?) async throws -> [EventRecord] {
        try await confined.run { store, _ in
            let calendars = try calendar.map { [try Self.calendar(named: $0, for: .event, in: store)] }
            let predicate = store.predicateForEvents(withStart: from, end: to, calendars: calendars)
            return store.events(matching: predicate).map(Self.record)
        }
    }

    func add(title: String, start: ToolDates.Reading, end: ToolDates.Reading, allDay: Bool, calendar: String?,
             location: String?, notes: String?) async throws -> EventRecord {
        try await confined.run { store, cancellation in
            let event = EKEvent(eventStore: store)
            event.title = title
            event.calendar = try Self.calendar(named: calendar, for: .event, in: store)
            event.startDate = start.date
            // EventKit ends an all-day event on the last second of its last day: given the
            // midnight after, it would run a day longer.
            event.endDate = allDay ? end.date.addingTimeInterval(-1) : end.date
            event.isAllDay = allDay
            event.location = location
            event.notes = notes
            try cancellation.check()
            try store.save(event, span: .thisEvent, commit: true)
            return Self.record(event)
        }
    }

    func event(id: String) async throws -> (event: EventRecord, detail: ItemDetail)? {
        try await confined.run { store, _ in
            guard let event = store.calendarItem(withIdentifier: id) as? EKEvent else { return nil }
            var detail = Self.detail(event)
            detail.status = Self.word(event.status)
            detail.availability = Self.word(event.availability)
            detail.organizer = event.organizer.map(Self.participant)
            detail.attendees = (event.attendees ?? []).map(Self.participant)
            return (event: Self.record(event), detail: detail)
        }
    }

    // What `show` reads, in words

    /// What an event and a reminder both have: notes, a link, rules and alarms.
    static func detail(_ item: EKCalendarItem) -> ItemDetail {
        ItemDetail(notes: item.notes, link: item.url?.absoluteString,
                   repeats: (item.recurrenceRules ?? []).map(Self.repeats),
                   alarms: (item.alarms ?? []).map(Self.alarm))
    }

    private static let weekdays = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]

    private static let months = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October",
                                 "November", "December"]

    /// `2nd`, `last`, `2nd to last`: EventKit counts from the end in negatives.
    static func nth(_ number: Int) -> String {
        if number < 0 { return number == -1 ? "last" : nth(-number) + " to last" }
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.numberStyle = .ordinal
        return formatter.string(from: number as NSNumber) ?? String(number)
    }

    /// A rule in words: `every week`, `every 2 weeks on Monday, Thursday (weeks from Monday)`,
    /// `every month on the 2nd Tuesday`, `every month on the 1st, 15th of the month, 12 times`,
    /// `every year on the 100th day of the year`. The day a week begins on is said where it decides
    /// the dates: a rule of every few weeks on named days, one that keeps only some of a week's
    /// days, and one of numbered weeks of the year; a rule that does not name it (0) has none said.
    /// The end is said as the moment it is, since a day read off it can be the day before here.
    static func repeats(_ rule: EKRecurrenceRule) -> String {
        let unit: String
        switch rule.frequency {
        case .daily: unit = "day"
        case .weekly: unit = "week"
        case .monthly: unit = "month"
        case .yearly: unit = "year"
        @unknown default: unit = "interval"
        }
        var text = rule.interval <= 1 ? "every \(unit)" : "every \(rule.interval) \(unit)s"
        let days = (rule.daysOfTheWeek ?? []).compactMap { day in
            weekdays.indices.contains(day.dayOfTheWeek.rawValue - 1)
                ? (day.weekNumber == 0 ? "" : "the \(nth(day.weekNumber)) ") + weekdays[day.dayOfTheWeek.rawValue - 1] : nil
        }
        if !days.isEmpty { text += " on " + days.joined(separator: ", ") }
        let dates = (rule.daysOfTheMonth ?? []).map { nth($0.intValue) }
        if !dates.isEmpty { text += " on the " + dates.joined(separator: ", ") + " of the month" }
        let months = (rule.monthsOfTheYear ?? []).compactMap { Self.months.indices.contains($0.intValue - 1) ? Self.months[$0.intValue - 1] : nil }
        if !months.isEmpty { text += " in " + months.joined(separator: ", ") }
        let weeks = (rule.weeksOfTheYear ?? []).map { nth($0.intValue) }
        if !weeks.isEmpty { text += " in the " + weeks.joined(separator: ", ") + " week of the year" }
        let yearDays = (rule.daysOfTheYear ?? []).map { nth($0.intValue) }
        if !yearDays.isEmpty { text += " on the " + yearDays.joined(separator: ", ") + " day of the year" }
        let picked = (rule.setPositions ?? []).map { nth($0.intValue) }
        let weekly = rule.frequency == .weekly && !days.isEmpty && (rule.interval > 1 || !picked.isEmpty)
        if weekly || !weeks.isEmpty, weekdays.indices.contains(rule.firstDayOfTheWeek - 1) {
            text += " (weeks from \(weekdays[rule.firstDayOfTheWeek - 1]))"
        }
        if !picked.isEmpty { text += " (only the " + picked.joined(separator: ", ") + " of those days)" }
        if let end = rule.recurrenceEnd {
            if let date = end.endDate {
                text += " until " + ToolDates.write(date)
            } else if end.occurrenceCount > 0 {
                text += ", \(end.occurrenceCount) times"
            }
        }
        return text
    }

    /// An alarm in words: at a moment, a span before or after the item's start, or on arriving at
    /// or leaving a place.
    static func alarm(_ alarm: EKAlarm) -> String {
        let time = time(alarm)
        guard alarm.structuredLocation != nil || alarm.proximity != .none else { return time ?? "at the start" }
        return ([geofence(alarm)] + (time.map { [$0] } ?? [])).joined(separator: ", ")
    }

    /// An alarm's moment or its span from the item's start, or nil for one that names neither.
    private static func time(_ alarm: EKAlarm) -> String? {
        if let date = alarm.absoluteDate { return "at " + ToolDates.write(date) }
        let offset = alarm.relativeOffset
        guard offset.isFinite, abs(offset) >= 1, abs(offset) < 1e9 else { return nil }
        return span(abs(offset)) + (offset < 0 ? " before" : " after")
    }

    /// `on arriving at Home (37.76000, -122.42000, within 100 m)`, `on leaving Work`: the place's
    /// name, and its middle and radius where the alarm carries them (a radius of 0 is the system's own).
    private static func geofence(_ alarm: EKAlarm) -> String {
        let place = alarm.structuredLocation
        let name = place?.title.flatMap { $0.isEmpty ? nil : $0 } ?? "a place with no name"
        var text: String
        switch alarm.proximity {
        case .enter: text = "on arriving at " + name
        case .leave: text = "on leaving " + name
        default: text = "at \(name), arriving or leaving not said"
        }
        var measured: [String] = []
        if let middle = place?.geoLocation?.coordinate { measured.append(String(format: "%.5f, %.5f", middle.latitude, middle.longitude)) }
        if let radius = place?.radius, radius.isFinite, radius > 0 { measured.append(String(format: "within %.0f m", radius)) }
        if !measured.isEmpty { text += " (" + measured.joined(separator: ", ") + ")" }
        return text
    }

    /// A span in its units: `15m`, `1h 30m`, `1d`.
    static func span(_ seconds: TimeInterval) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US")
        let formatter = DateComponentsFormatter()
        formatter.calendar = calendar
        formatter.allowedUnits = [.day, .hour, .minute, .second]
        formatter.unitsStyle = .abbreviated
        return formatter.string(from: seconds.rounded()) ?? "\(Int(seconds.rounded()))s"
    }

    /// One invited: the name, the address where the invitation carries one, what they answered,
    /// whether it is a room, a group or a resource, and whether they are optional, the chair, or
    /// the person.
    static func participant(_ participant: EKParticipant) -> String {
        var address: String?
        if participant.url.scheme?.lowercased() == "mailto" {
            let raw = String(participant.url.absoluteString.dropFirst("mailto:".count))
            address = raw.removingPercentEncoding ?? raw
        }
        var role: String?
        switch participant.participantRole {
        case .optional: role = "optional"
        case .chair: role = "chair"
        default: role = nil
        }
        return PhoneTool.line([participant.name ?? address, participant.name == nil ? nil : address,
                               word(participant.participantStatus), word(participant.participantType), role, participant.isCurrentUser ? "the person" : nil])
    }

    static func word(_ status: EKParticipantStatus) -> String? {
        switch status {
        case .pending: "not answered"
        case .accepted: "accepted"
        case .declined: "declined"
        case .tentative: "tentative"
        case .delegated: "delegated"
        case .completed: "completed"
        case .inProcess: "in process"
        default: nil
        }
    }

    /// Nothing for a person, or for a kind the invitation does not say.
    static func word(_ type: EKParticipantType) -> String? {
        switch type {
        case .room: "room"
        case .resource: "resource"
        case .group: "group"
        default: nil
        }
    }

    static func word(_ status: EKEventStatus) -> String? {
        switch status {
        case .confirmed: "confirmed"
        case .tentative: "tentative"
        case .canceled: "cancelled"
        default: nil
        }
    }

    static func word(_ availability: EKEventAvailability) -> String? {
        switch availability {
        case .busy: "busy"
        case .free: "free"
        case .tentative: "tentative"
        case .unavailable: "unavailable"
        default: nil
        }
    }

    /// A reminder's priority as Reminders says it: 1 to 4 high, 5 medium, 6 to 9 low, none otherwise.
    static func priority(_ priority: Int) -> String? {
        switch priority {
        case 1...4: "high"
        case 5: "medium"
        case 6...9: "low"
        default: nil
        }
    }

    /// EventKit ends an all-day event on the last second of its last day; the record ends it at
    /// the midnight after, as `EventStore.add` was given it.
    static func record(_ event: EKEvent) -> EventRecord {
        var end: Date = event.endDate
        if event.isAllDay {
            let days = Calendar.current
            let last = days.startOfDay(for: end.addingTimeInterval(-1))
            end = days.date(byAdding: .day, value: 1, to: last) ?? end
        }
        return EventRecord(id: event.calendarItemIdentifier, title: event.title ?? "", calendar: event.calendar?.title ?? "",
                           start: event.startDate, end: end, allDay: event.isAllDay, location: event.location)
    }
}
#endif
