import Foundation
import HealthKit
import TopoTools
import UIKit
import XCTest

@testable import Topo

/// A permission standing where the test puts it, counting its prompts.
private final class Permission: Authorizer, @unchecked Sendable {
    let name = "Health"
    private let lock = NSLock()
    private var standing: Access
    /// What the prompt leaves standing, and whether it says it was granted.
    private let after: Access
    private var _prompts = 0

    init(_ standing: Access = .granted, after: Access = .granted) {
        self.standing = standing
        self.after = after
    }

    var prompts: Int { lock.withLock { _prompts } }
    func access() async -> Access { lock.withLock { standing } }
    func request() async -> Bool {
        lock.withLock {
            _prompts += 1
            standing = after
            return after == .granted
        }
    }
}

/// Health as the test fills it, remembering what it was asked.
private final class Health: HealthSource, @unchecked Sendable {
    private let lock = NSLock()
    var readings: [String: [HealthReading]] = [:]
    var newest: [String: HealthSample] = [:]
    var stretches: [SleepInterval] = []
    var sessions: [WorkoutRecord] = []
    var failure: ToolFailure?
    private var _asked: [String] = []

    var asked: [String] { lock.withLock { _asked } }
    private func note(_ line: String) { lock.withLock { _asked.append(line) } }

    func readings(_ measure: String, from: Date, to: Date, by bucket: HealthBucket?, anchor: Date) async throws -> [HealthReading] {
        note("readings \(measure) \(stamp(from)) \(stamp(to)) \(bucket?.rawValue ?? "-") \(stamp(anchor))")
        if let failure { throw failure }
        return readings[measure] ?? []
    }

    func latest(_ measure: String) async throws -> HealthSample? {
        note("latest \(measure)")
        return newest[measure]
    }

    func sleep(from: Date, to: Date, limit: Int) async throws -> [SleepInterval] {
        note("sleep \(stamp(from)) \(stamp(to)) \(limit)")
        return stretches
    }

    func workouts(from: Date, to: Date, limit: Int) async throws -> [WorkoutRecord] {
        note("workouts \(stamp(from)) \(stamp(to)) \(limit)")
        return sessions
    }
}

/// Eight hours behind Greenwich with no summer time, so every expected line is the same wherever
/// the suite runs.
private let pacific = TimeZone(secondsFromGMT: -8 * 3600)!

private func at(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }
private func stamp(_ date: Date) -> String { ToolDates.write(date, in: pacific) }

final class HealthToolTests: XCTestCase {
    private let now = at("2026-12-12T15:30:00-08:00")

    private func tool(_ health: Health = Health(), _ permission: Permission = Permission(),
                      state: UIApplication.State = .active) -> HealthTool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = pacific
        let moment = now
        return HealthTool(source: health, authorizer: permission, broker: PermissionBroker(), state: { state }, now: { moment },
                          calendar: calendar)
    }

    // MARK: The table

    func testEveryMeasureHasAHealthKitTypeItsUnitCanRead() {
        let quantities = HealthKitSource.quantities
        XCTAssertEqual(Set(quantities.keys), Set(HealthMeasure.all.map(\.name)))
        XCTAssertEqual(Set(HealthMeasure.all.map(\.name)).count, HealthMeasure.all.count, "a measure is named twice")
        for (name, quantity) in quantities {
            // A statistics read in a unit its type is not compatible with is an exception, not an error.
            XCTAssertTrue(HKQuantityType(quantity.identifier).is(compatibleWith: quantity.unit), name)
            XCTAssertTrue(quantity.scale.isFinite && quantity.scale > 0, name)
        }
        XCTAssertEqual(HealthKitSource.reads.count, quantities.count + 2, "every measure, sleep and workouts, each once")
    }

    /// The number said is in the unit the measure names: HealthKit holds a fraction for a
    /// percentage, and any length, time or speed in whatever unit it was saved in.
    func testAQuantityIsSaidInItsMeasuresUnit() throws {
        let perSecond = HKUnit.meter().unitDivided(by: .second())
        for (name, held, said) in [
            ("hrv", HKQuantity(unit: .second(), doubleValue: 0.062), 62.0), ("oxygen", HKQuantity(unit: .percent(), doubleValue: 0.97), 97),
            ("body-fat", HKQuantity(unit: .percent(), doubleValue: 0.2), 20), ("distance", HKQuantity(unit: .meter(), doubleValue: 6214), 6.214),
            ("height", HKQuantity(unit: .meter(), doubleValue: 1.8), 180), ("walking-speed", HKQuantity(unit: perSecond, doubleValue: 1), 3.6),
            ("exercise", HKQuantity(unit: .hour(), doubleValue: 1), 60), ("weight", HKQuantity(unit: .gram(), doubleValue: 71400), 71.4),
            ("water", HKQuantity(unit: .liter(), doubleValue: 1.5), 1500),
        ] {
            let quantity = try XCTUnwrap(HealthKitSource.quantities[name])
            XCTAssertEqual(try XCTUnwrap(quantity.value(held)), said, accuracy: 0.0001, name)
        }
        XCTAssertNil(try XCTUnwrap(HealthKitSource.quantities["steps"]).value(HKQuantity(unit: .meter(), doubleValue: 1)))
    }

    /// A total asked of a type that does not add up, or an average of one that does, is an exception.
    func testATotalIsAskedOnlyOfWhatAddsUp() {
        for (name, quantity) in HealthKitSource.quantities {
            let cumulative = HKQuantityType(quantity.identifier).aggregationStyle == .cumulative
            XCTAssertEqual(HealthKitSource.options(quantity).contains(.cumulativeSum), cumulative, name)
            XCTAssertEqual(HealthKitSource.options(quantity).contains(.discreteAverage), !cumulative, name)
        }
    }

    func testTheGlanceNamesOnlyMeasures() {
        for name in HealthTool.glance { XCTAssertNotNil(HealthMeasure.named(name), name) }
    }

    // MARK: Parsing

    func testADayIsTodayUnlessOneIsNamed() throws {
        XCTAssertEqual(try tool().parse(["day"]), .day(from: at("2026-12-12T00:00:00-08:00"), to: at("2026-12-13T00:00:00-08:00")))
        XCTAssertEqual(try tool().parse(["day", "2026-12-01"]),
                       .day(from: at("2026-12-01T00:00:00-08:00"), to: at("2026-12-02T00:00:00-08:00")))
    }

    func testAReadIsTodaySoFarUnlessASpanIsNamed() throws {
        let steps = try XCTUnwrap(HealthMeasure.named("steps"))
        XCTAssertEqual(try tool().parse(["read", "steps"]),
                       .read(measure: steps, from: at("2026-12-12T00:00:00-08:00"), to: now, by: nil))
        // A --to that is a day runs to its end, and with no --from the span is that day.
        XCTAssertEqual(try tool().parse(["read", "steps", "--to", "2026-12-10"]),
                       .read(measure: steps, from: at("2026-12-10T00:00:00-08:00"), to: at("2026-12-11T00:00:00-08:00"), by: nil))
        XCTAssertEqual(try tool().parse(["read", "steps", "--from", "2026-12-01", "--to", "2026-12-07", "--by", "day"]),
                       .read(measure: steps, from: at("2026-12-01T00:00:00-08:00"), to: at("2026-12-08T00:00:00-08:00"), by: .day))
        XCTAssertEqual(try tool().parse(["read", "steps", "--from", "2026-12-12T09:00", "--to", "2026-12-12T12:00"]),
                       .read(measure: steps, from: at("2026-12-12T09:00:00-08:00"), to: at("2026-12-12T12:00:00-08:00"), by: nil))
    }

    func testSleepIsLastNightAndWorkoutsTheLastWeek() throws {
        XCTAssertEqual(try tool().parse(["sleep"]), .sleep(from: at("2026-12-11T18:00:00-08:00"), to: now))
        // A day names the night that ends on it, whole: from 18:00 the evening before to 18:00.
        let night = HealthTool.Call.sleep(from: at("2026-12-10T18:00:00-08:00"), to: at("2026-12-11T18:00:00-08:00"))
        XCTAssertEqual(try tool().parse(["sleep", "--from", "2026-12-11", "--to", "2026-12-11"]), night)
        XCTAssertEqual(try tool().parse(["sleep", "--to", "2026-12-11"]), night)
        XCTAssertEqual(try tool().parse(["sleep", "--from", "2026-12-11"]), .sleep(from: at("2026-12-10T18:00:00-08:00"), to: now))
        XCTAssertEqual(try tool().parse(["sleep", "--from", "2026-12-11T02:00", "--to", "2026-12-11T05:00"]),
                       .sleep(from: at("2026-12-11T02:00:00-08:00"), to: at("2026-12-11T05:00:00-08:00")))
        XCTAssertEqual(try tool().parse(["workouts"]), .workouts(from: at("2026-12-05T00:00:00-08:00"), to: now))
    }

    func testWhatTheToolDoesNotTakeIsAUsageError() async {
        let health = Health()
        let permission = Permission(.undetermined)
        let tool = tool(health, permission)
        for arguments in [
            [], ["steps"], ["read"], ["read", "moods"], ["latest", "moods"], ["read", "steps", "--by", "fortnight"],
            ["read", "steps", "--from", "soon"], ["read", "steps", "--from", "2026-12-12", "--to", "2026-12-01"],
            ["read", "steps", "--from", "2026-01-01", "--by", "hour"], ["day", "2026-12-12T09:00"], ["day", "--by", "day"],
            ["sleep", "--from", "2026-01-01"], ["sleep", "--by", "day"], ["types", "--from", "2026-12-01"], ["write", "steps", "1"],
        ] {
            let reply = await tool.run(arguments)
            XCTAssertEqual(reply.status, ToolReply.usage, arguments.joined(separator: " "))
        }
        // A call the tool does not take asks for nothing and reads nothing.
        XCTAssertEqual(permission.prompts, 0)
        XCTAssertEqual(health.asked, [])
    }

    // MARK: The permission

    func testTypesNeedsNoPermission() async {
        let permission = Permission(.undetermined)
        let reply = await tool(Health(), permission, state: .background).run(["types"])
        XCTAssertEqual(reply.status, ToolReply.ok)
        XCTAssertTrue(reply.text.hasPrefix("steps | count | steps\ndistance | km | walked and run\n"), reply.text)
        XCTAssertEqual(reply.text.split(separator: "\n").count, HealthMeasure.all.count)
        XCTAssertEqual(permission.prompts, 0)
    }

    func testTheSheetIsNotAskedForBehindAnotherApp() async {
        let health = Health()
        let permission = Permission(.undetermined)
        let reply = await tool(health, permission, state: .background).run(["read", "steps"])
        XCTAssertEqual(reply, HealthTool.offScreen)
        XCTAssertEqual(permission.prompts, 0)
        XCTAssertEqual(health.asked, [])
    }

    /// A widget's tap in the background: the permission is noted as never asked for, which is what
    /// brings Topo forward to ask (`WidgetActions`), rather than answered as the mind's call is.
    func testAWidgetsTapInTheBackgroundNotesThePermission() async {
        let health = Health()
        let permission = Permission(.undetermined)
        let unasked = Unasked()
        let tool = tool(health, permission, state: .background)
        let reply = await PermissionBroker.$unasked.withValue(unasked) { await tool.run(["read", "steps"]) }
        XCTAssertEqual(reply.status, ToolReply.denied)
        XCTAssertEqual(unasked.names, [permission.name])
        XCTAssertEqual(permission.prompts, 0)
        XCTAssertEqual(health.asked, [])
    }

    func testTheFirstCallOnTheScreenAsksOnce() async {
        let health = Health()
        health.readings["steps"] = [HealthReading(start: at("2026-12-12T00:00:00-08:00"), end: now, sum: 8432)]
        let permission = Permission(.undetermined)
        let tool = tool(health, permission)
        let first = await tool.run(["read", "steps"])
        let second = await tool.run(["read", "steps"])
        XCTAssertEqual(first.text, "steps: 8432 count\n")
        XCTAssertEqual(second.text, "steps: 8432 count\n")
        XCTAssertEqual(permission.prompts, 1)
    }

    func testASheetThatSettledNothingSaysSoAndReadsNothing() async {
        let health = Health()
        let permission = Permission(.undetermined, after: .undetermined)
        let reply = await tool(health, permission).run(["read", "steps"])
        XCTAssertEqual(reply, HealthTool.unsettled)
        XCTAssertEqual(health.asked, [])
    }

    // MARK: Answers

    func testAMeasureThatAddsUpIsATotalAndOneThatDoesNotIsAnAverage() async {
        let health = Health()
        health.readings["steps"] = [HealthReading(start: at("2026-12-12T00:00:00-08:00"), end: now, sum: 8432)]
        health.readings["heart-rate"] = [HealthReading(start: at("2026-12-12T00:00:00-08:00"), end: now, average: 62.456, low: 48, high: 121)]
        let tool = tool(health)
        let steps = await tool.run(["read", "steps"])
        XCTAssertEqual(steps.text, "steps: 8432 count\n")
        let heart = await tool.run(["read", "heart-rate"])
        XCTAssertEqual(heart.text, "heart-rate: avg 62.46, low 48, high 121 count/min\n")
        XCTAssertEqual(health.asked, [
            "readings steps 2026-12-12T00:00:00-08:00 2026-12-12T15:30:00-08:00 - 2026-12-12T00:00:00-08:00",
            "readings heart-rate 2026-12-12T00:00:00-08:00 2026-12-12T15:30:00-08:00 - 2026-12-12T00:00:00-08:00",
        ])
    }

    func testASpanByDayIsALineADayAndByHourALineAnHour() async {
        let health = Health()
        health.readings["steps"] = [
            HealthReading(start: at("2026-12-10T00:00:00-08:00"), end: at("2026-12-11T00:00:00-08:00"), sum: 8432),
            // A day with nothing in it is no line.
            HealthReading(start: at("2026-12-11T00:00:00-08:00"), end: at("2026-12-12T00:00:00-08:00")),
            HealthReading(start: at("2026-12-12T00:00:00-08:00"), end: at("2026-12-13T00:00:00-08:00"), sum: 9120.5),
        ]
        let tool = tool(health)
        let days = await tool.run(["read", "steps", "--from", "2026-12-10", "--to", "2026-12-12", "--by", "day"])
        XCTAssertEqual(days.text, "2026-12-10 | 8432 count\n2026-12-12 | 9120.5 count\n")
        let hours = await tool.run(["read", "steps", "--from", "2026-12-10", "--to", "2026-12-10", "--by", "hour"])
        XCTAssertEqual(hours.text, "2026-12-10T00:00:00-08:00 | 8432 count\n2026-12-12T00:00:00-08:00 | 9120.5 count\n")
        XCTAssertEqual(health.asked.last, "readings steps 2026-12-10T00:00:00-08:00 2026-12-11T00:00:00-08:00 hour 2026-12-10T00:00:00-08:00")
    }

    func testNothingReadSaysItMayBeARefusal() async {
        let reply = await tool().run(["read", "steps"])
        XCTAssertEqual(reply.status, ToolReply.ok)
        XCTAssertEqual(reply.text, "Health has no steps in that span that Topo may read. \(HealthTool.unreadable)\n")
    }

    func testADayIsTheGlanceInItsOrderWithWhatThereIs() async {
        let health = Health()
        let start = at("2026-12-12T00:00:00-08:00"), end = at("2026-12-13T00:00:00-08:00")
        health.readings["weight"] = [HealthReading(start: start, end: end, average: 71.4, low: 71.4, high: 71.4)]
        health.readings["steps"] = [HealthReading(start: start, end: end, sum: 8432)]
        health.readings["distance"] = [HealthReading(start: start, end: end, sum: 6.214)]
        let reply = await tool(health).run(["day"])
        XCTAssertEqual(reply.text, "steps: 8432 count\ndistance: 6.21 km\nweight: avg 71.4, low 71.4, high 71.4 kg\n")
        XCTAssertEqual(health.asked.count, HealthTool.glance.count)
    }

    func testTheNewestReadingSaysWhenAndWhatTookIt() async {
        let health = Health()
        health.newest["weight"] = HealthSample(value: 71.4, start: at("2026-12-12T07:05:00-08:00"), end: at("2026-12-12T07:05:00-08:00"),
                                               source: "Scale")
        let tool = tool(health)
        let weight = await tool.run(["latest", "weight"])
        XCTAssertEqual(weight.text, "71.4 kg | 2026-12-12T07:05:00-08:00 | Scale\n")
        let glucose = await tool.run(["latest", "glucose"])
        XCTAssertEqual(glucose.text, "Health has no glucose that Topo may read. \(HealthTool.unreadable)\n")
    }

    func testANightIsOneLineForEachSourceByStage() async {
        let health = Health()
        func watch(_ stage: SleepStage, _ start: String, _ end: String) -> SleepInterval {
            SleepInterval(source: "Watch", stage: stage, start: at(start), end: at(end))
        }
        health.stretches = [
            watch(.core, "2026-12-11T23:00:00-08:00", "2026-12-12T02:00:00-08:00"),
            watch(.deep, "2026-12-12T02:00:00-08:00", "2026-12-12T03:30:00-08:00"),
            watch(.rem, "2026-12-12T03:30:00-08:00", "2026-12-12T05:00:00-08:00"),
            watch(.awake, "2026-12-12T05:00:00-08:00", "2026-12-12T05:10:00-08:00"),
            watch(.core, "2026-12-12T05:10:00-08:00", "2026-12-12T06:40:00-08:00"),
            SleepInterval(source: "Phone", stage: .inBed, start: at("2026-12-11T22:45:00-08:00"), end: at("2026-12-12T06:50:00-08:00")),
            // A nap that afternoon is counted with the night before it, and a stretch that ends
            // before it begins is no sleep.
            watch(.asleep, "2026-12-12T14:00:00-08:00", "2026-12-12T14:25:00-08:00"),
            watch(.core, "2026-12-12T09:00:00-08:00", "2026-12-12T08:00:00-08:00"),
        ]
        let reply = await tool(health).run(["sleep"])
        XCTAssertEqual(reply.text, """
        2026-12-12 | Phone | in bed 8h 5m | from 2026-12-11T22:45:00-08:00 to 2026-12-12T06:50:00-08:00
        2026-12-12 | Watch | asleep 7h 55m (core 4h 30m, deep 1h 30m, REM 1h 30m, asleep 25m) | awake 10m | from 2026-12-11T23:00:00-08:00 to 2026-12-12T14:25:00-08:00

        """)
        XCTAssertEqual(health.asked, ["sleep 2026-12-11T18:00:00-08:00 2026-12-12T15:30:00-08:00 \(HealthTool.stretches)"])
    }

    func testAnEveningStretchBelongsToTheNightItBegins() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = pacific
        let lines = HealthTool.nights([
            SleepInterval(source: "Watch", stage: .core, start: at("2026-12-11T17:30:00-08:00"), end: at("2026-12-11T17:50:00-08:00")),
            SleepInterval(source: "Watch", stage: .core, start: at("2026-12-11T18:30:00-08:00"), end: at("2026-12-11T19:00:00-08:00")),
        ], calendar: calendar)
        XCTAssertEqual(lines, [
            "2026-12-11 | Watch | asleep 20m (core 20m) | from 2026-12-11T17:30:00-08:00 to 2026-12-11T17:50:00-08:00",
            "2026-12-12 | Watch | asleep 30m (core 30m) | from 2026-12-11T18:30:00-08:00 to 2026-12-11T19:00:00-08:00",
        ])
    }

    func testWorkoutsAreALineEach() async {
        let health = Health()
        health.sessions = [
            WorkoutRecord(activity: "running", start: at("2026-12-11T07:00:00-08:00"), end: at("2026-12-11T07:42:00-08:00"),
                          duration: 42 * 60, energy: 512.2, distance: 7.5, heartRate: 151, source: "Watch"),
            WorkoutRecord(activity: "yoga", start: at("2026-12-09T18:00:00-08:00"), end: at("2026-12-09T19:05:00-08:00"),
                          duration: 65 * 60, energy: nil, distance: nil, heartRate: nil, source: "Watch"),
        ]
        let reply = await tool(health).run(["workouts"])
        XCTAssertEqual(reply.text, """
        2026-12-11T07:00:00-08:00 | running | 42m | 7.5 km | 512.2 kcal | avg 151 count/min | Watch
        2026-12-09T18:00:00-08:00 | yoga | 1h 5m | Watch

        """)
        XCTAssertEqual(health.asked, ["workouts 2026-12-05T00:00:00-08:00 2026-12-12T15:30:00-08:00 \(HealthTool.listed)"])
    }

    func testAFailureOfHealthIsItsOwnSentence() async {
        let health = Health()
        health.failure = ToolFailure("Health cannot be read while the phone is locked")
        let reply = await tool(health).run(["read", "steps"])
        XCTAssertEqual(reply.status, ToolReply.failed)
        XCTAssertEqual(reply.text, "topo: Health cannot be read while the phone is locked\n")
    }

    func testNumbersAndSpans() {
        XCTAssertEqual(HealthTool.number(8432), "8432")
        XCTAssertEqual(HealthTool.number(62.456), "62.46")
        XCTAssertEqual(HealthTool.number(0.004), "0")
        XCTAssertEqual(HealthTool.number(-1.5), "-1.5")
        XCTAssertEqual(HealthTool.span(58 * 60), "58m")
        XCTAssertEqual(HealthTool.span(7 * 3600 + 12 * 60), "7h 12m")
        XCTAssertEqual(HealthTool.span(.infinity), "0m")
    }

    func testAWidgetRunsItOnlyOnceUnlocked() {
        XCTAssertNotNil(WidgetAction.run(["health", "read", "steps"]).unlockReason)
    }
}
