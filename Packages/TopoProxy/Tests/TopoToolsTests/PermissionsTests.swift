import Foundation
import Testing
@testable import TopoTools

/// A permission whose standing and prompt the test sets, counting the prompts.
final class FakeAuthorizer: Authorizer, @unchecked Sendable {
    let name: String
    private let lock = NSLock()
    private var standing: Access
    private let answer: Bool
    private let delay: Duration
    private var _prompts = 0

    init(_ standing: Access, answer: Bool = true, delay: Duration = .zero, name: String = "Reminders") {
        self.name = name
        self.standing = standing
        self.answer = answer
        self.delay = delay
    }

    var prompts: Int { lock.withLock { _prompts } }

    func access() async -> Access { lock.withLock { standing } }

    func request() async -> Bool {
        lock.withLock { _prompts += 1 }
        try? await Task.sleep(for: delay)
        lock.withLock { standing = answer ? .granted : .denied }
        return answer
    }
}

/// A prompt that stays up until its gate finishes, then grants.
private struct HeldPrompt: Authorizer {
    let name = "Reminders"
    let gate: AsyncStream<Void>
    func access() async -> Access { .undetermined }
    func request() async -> Bool {
        for await _ in gate {}
        return true
    }
}

@Suite struct PermissionBrokerTests {
    @Test func grantedGoesAheadWithNoPrompt() async {
        let fake = FakeAuthorizer(.granted)
        #expect(await PermissionBroker().admit(fake) == nil)
        #expect(fake.prompts == 0)
    }

    /// Review focus 12: a refusal is a refusal, with where to allow it, and asks nothing.
    @Test func deniedAndRestrictedAreRefusalsAndPromptNothing() async throws {
        for standing in [Access.denied, .restricted] {
            let fake = FakeAuthorizer(standing)
            let reply = try #require(await PermissionBroker().admit(fake))
            #expect(reply.status == ToolReply.denied)
            #expect(reply.text.contains("Reminders"))
            #expect(fake.prompts == 0)
        }
    }

    /// Codex on #214: restricted says where it is lifted too, not only denied.
    @Test func deniedAndRestrictedEachSayWhereInSettings() async throws {
        let denied = try #require(await PermissionBroker().admit(FakeAuthorizer(.denied)))
        #expect(denied.text.contains("Settings app, under Apps › Topo › Reminders"))
        let restricted = try #require(await PermissionBroker().admit(FakeAuthorizer(.restricted)))
        #expect(restricted.text.contains("Settings app, under Screen Time › Content & Privacy Restrictions › Reminders"))
        #expect(restricted.text.contains("Settings › General › VPN & Device Management"))
    }

    /// P7c review focus 6: HomeKit's switch is under Privacy & Security, and a refusal says so
    /// rather than pointing at the app's own settings, where it is not.
    @Test func homeDeniedNamesSettings() async throws {
        let denied = try #require(await PermissionBroker().admit(FakeAuthorizer(.denied, name: "HomeKit")))
        #expect(denied.status == ToolReply.denied)
        #expect(denied.text.contains("Settings app, under Privacy & Security › HomeKit › Topo"))
        #expect(!denied.text.contains("Apps › Topo"))
        let refused = try #require(await PermissionBroker().admit(FakeAuthorizer(.undetermined, answer: false, name: "HomeKit")))
        #expect(refused.status == ToolReply.denied)
        #expect(refused.text.contains("Privacy & Security › HomeKit › Topo"))
    }

    @Test func homeRestrictedNamesSettings() async throws {
        let restricted = try #require(await PermissionBroker().admit(FakeAuthorizer(.restricted, name: "HomeKit")))
        #expect(restricted.status == ToolReply.denied)
        #expect(restricted.text.contains("HomeKit is restricted on this phone"))
        #expect(restricted.text.contains("Settings › General › VPN & Device Management"))
        #expect(restricted.text.contains("Privacy & Security › HomeKit › Topo"))
        #expect(!restricted.text.contains("Content & Privacy Restrictions"))
    }

    @Test func undeterminedAsksOnceAndFollowsTheAnswer() async throws {
        let yes = FakeAuthorizer(.undetermined, answer: true)
        let broker = PermissionBroker()
        #expect(await broker.admit(yes) == nil)
        #expect(await broker.admit(yes) == nil)
        #expect(yes.prompts == 1)
        let no = FakeAuthorizer(.undetermined, answer: false)
        #expect(try #require(await broker.admit(no)).status == ToolReply.denied)
        #expect(try #require(await broker.admit(no)).status == ToolReply.denied)
        #expect(no.prompts == 1)
    }

    /// Review focus 11: calls at the same moment share one prompt.
    @Test func concurrentCallsShareOnePrompt() async {
        let fake = FakeAuthorizer(.undetermined, answer: true, delay: .milliseconds(200))
        let broker = PermissionBroker()
        await withTaskGroup(of: ToolReply?.self) { group in
            for _ in 0..<5 { group.addTask { await broker.admit(fake) } }
            for await reply in group { #expect(reply == nil) }
        }
        #expect(fake.prompts == 1)
    }

    /// A call back late from a prompt that has gone, with another up since (the first ended with
    /// the permission still undetermined), leaves the second up for the calls after it to wait on.
    @Test func aLateWaiterOnOnePromptLeavesTheNextOneUp() async {
        let (gate, open) = AsyncStream<Void>.makeStream()
        let broker = PermissionBroker()
        let first = Task { false }
        let caller = Task { await broker.admit(HeldPrompt(gate: gate)) }
        while await broker.asking["Reminders"] == nil { await Task.yield() }

        await broker.answered(first, for: "Reminders")
        #expect(await broker.asking["Reminders"] != nil, "a late waiter let go of a prompt it never waited on")

        open.finish()
        #expect(await caller.value == nil)
        #expect(await broker.asking["Reminders"] == nil, "a prompt answered was kept")
    }

    /// A widget's tap in the background asks nothing: a permission never asked is kept by name,
    /// the call answered as needing Topo in front, and the same call outside it asks as before.
    @Test func undeterminedUnderUnaskedPromptsNothingAndSaysSo() async throws {
        let fake = FakeAuthorizer(.undetermined, name: "Alarms")
        let unasked = Unasked()
        let broker = PermissionBroker()
        let reply = try #require(await PermissionBroker.$unasked.withValue(unasked) { await broker.admit(fake) })
        #expect(reply.status == ToolReply.denied)
        #expect(reply.text.contains("asks only with Topo in front"))
        #expect(unasked.names == ["Alarms"])
        #expect(fake.prompts == 0)
        // Granted or refused already, there is nothing to ask, and the box stays empty.
        let granted = Unasked()
        #expect(await PermissionBroker.$unasked.withValue(granted) { await broker.admit(FakeAuthorizer(.granted)) } == nil)
        #expect(granted.isEmpty)
        // In front, the same call asks.
        #expect(await broker.admit(fake) == nil)
        #expect(fake.prompts == 1)
    }
}

@Suite struct MacPermissionTests {
    @Test func theMacsRefusalsNameTheMacsOwnSettings() async {
        let broker = PermissionBroker(mac: true)
        for (authorizer, word) in [(FakeAuthorizer(.denied, name: "Calendars"), "System Settings, under Privacy & Security › Calendars › Topo Hub"),
                                   (FakeAuthorizer(.undetermined, answer: false), "Privacy & Security › Reminders › Topo Hub"),
                                   (FakeAuthorizer(.restricted), "restricted on this Mac")] {
            let reply = await broker.admit(authorizer)
            #expect(reply?.status == ToolReply.denied)
            #expect(reply?.text.contains(word) == true)
            #expect(reply?.text.contains("phone") == false)
        }
        #expect(await broker.admit(FakeAuthorizer(.granted)) == nil)
    }

    @Test func thePhonesRefusalIsUnchanged() async {
        let reply = await PermissionBroker().admit(FakeAuthorizer(.denied))
        #expect(reply?.text.contains("on this phone") == true)
    }
}

@Suite struct ArgumentsTests {
    @Test func wordsOptionsAndFlags() throws {
        let parsed = try Arguments(["add", "Buy milk", "--list", "Home", "--due=2026-09-27", "--done", "--", "--literal"],
                                   options: ["list", "due"], flags: ["done"])
        #expect(parsed.words == ["add", "Buy milk", "--literal"])
        #expect(parsed.options == ["list": "Home", "due": "2026-09-27"])
        #expect(parsed.flags == ["done"])
        #expect(throws: Arguments.Refusal.unknown("--nope")) { try Arguments(["--nope"]) }
        #expect(throws: Arguments.Refusal.missingValue("--list")) { try Arguments(["--list"], options: ["list"]) }
    }

    /// Codex on #214: an option's value is never the next option. `--notes --done` is `--notes`
    /// missing its value, not a note reading "--done"; `--notes=--done` says it on purpose.
    @Test func theNextOptionIsNotAValue() throws {
        #expect(throws: Arguments.Refusal.missingValue("--notes")) {
            try Arguments(["add", "Milk", "--notes", "--done"], options: ["notes"], flags: ["done"])
        }
        #expect(throws: Arguments.Refusal.missingValue("--notes")) {
            try Arguments(["add", "Milk", "--notes", "--list", "Home"], options: ["notes", "list"])
        }
        #expect(throws: Arguments.Refusal.missingValue("--notes")) { try Arguments(["--notes", "--", "x"], options: ["notes"]) }
        let inline = try Arguments(["--notes=--done", "--list", "-5"], options: ["notes", "list"], flags: ["done"])
        #expect(inline.options == ["notes": "--done", "list": "-5"])
        #expect(inline.flags.isEmpty)
    }

    /// An option given more than once keeps every value in `values`, in order, and its last in
    /// `options`.
    @Test func repeatedOptionKeepsEveryValue() throws {
        let parsed = try Arguments(["Start?", "--action", "ok:OK", "--action=no:Not now", "--at", "x"], options: ["action", "at"])
        #expect(parsed.values["action"] == ["ok:OK", "no:Not now"])
        #expect(parsed.options["action"] == "no:Not now")
        #expect(parsed.values["at"] == ["x"])
        #expect(parsed.words == ["Start?"])
    }

    /// Codex on #214: an option one form takes, given to another, is refused rather than ignored.
    @Test func onlyRefusesAnOptionTheFormDoesNotTake() throws {
        let parsed = try Arguments(["add", "Milk", "--due-before", "2026-09-28", "--done"], options: ["due-before"], flags: ["done"])
        #expect(throws: Arguments.Refusal.notTaken("--done", by: "reminders add")) { try parsed.only(["due-before"], for: "reminders add") }
        #expect(throws: Arguments.Refusal.notTaken("--due-before", by: "reminders add")) { try parsed.only(["done"], for: "reminders add") }
        try parsed.only(["due-before", "done"], for: "reminders")
    }
}

@Suite struct ToolDatesTests {
    let zone = TimeZone(identifier: "America/Los_Angeles")!

    @Test func readsOffsetsLocalTimesAndDays() throws {
        let utc = try #require(ToolDates.read("2026-09-26T21:30:00Z", in: zone))
        #expect(utc.hasTime && ToolDates.write(utc.date, in: zone) == "2026-09-26T14:30:00-07:00")
        let local = try #require(ToolDates.read("2026-09-26T14:30", in: zone))
        #expect(local.date == utc.date)
        let day = try #require(ToolDates.read("2026-09-27", in: zone))
        #expect(!day.hasTime && ToolDates.day(day.date, in: zone) == "2026-09-27")
        #expect(ToolDates.read("tomorrow", in: zone) == nil)
        #expect(ToolDates.read("2026-13-40", in: zone) == nil)
    }

    @Test func durations() {
        #expect(ToolDates.duration("90s") == 90)
        #expect(ToolDates.duration("15m") == 900)
        #expect(ToolDates.duration("2h") == 7200)
        #expect(ToolDates.duration("1d") == 86400)
        #expect(ToolDates.duration("30") == 30)
        #expect(ToolDates.duration("-5m") == nil)
        #expect(ToolDates.duration("soon") == nil)
    }
}
