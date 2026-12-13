import Foundation
import HealthKit
import TopoTools
import UIKit

/// One kind of number Health keeps that `topo health` reads, under the name the tool takes.
struct HealthMeasure: Sendable, Equatable {
    var name: String
    /// The unit every answer is in, whatever the person's own units are, so a line never has to
    /// be guessed at.
    var unit: String
    var what: String

    /// Every measure the tool takes. `HealthKitSource.quantities` names the HealthKit type and
    /// unit behind each, and the suite holds the two to each other.
    static let all: [HealthMeasure] = [
        HealthMeasure(name: "steps", unit: "count", what: "steps"),
        HealthMeasure(name: "distance", unit: "km", what: "walked and run"),
        HealthMeasure(name: "cycling-distance", unit: "km", what: "cycled"),
        HealthMeasure(name: "swimming-distance", unit: "km", what: "swum"),
        HealthMeasure(name: "flights", unit: "count", what: "flights of stairs climbed"),
        HealthMeasure(name: "active-energy", unit: "kcal", what: "energy burned moving"),
        HealthMeasure(name: "resting-energy", unit: "kcal", what: "energy burned at rest"),
        HealthMeasure(name: "exercise", unit: "min", what: "exercise minutes"),
        HealthMeasure(name: "stand", unit: "min", what: "minutes standing"),
        HealthMeasure(name: "daylight", unit: "min", what: "time in daylight"),
        HealthMeasure(name: "water", unit: "mL", what: "water drunk"),
        HealthMeasure(name: "caffeine", unit: "mg", what: "caffeine taken"),
        HealthMeasure(name: "energy-eaten", unit: "kcal", what: "energy eaten"),
        HealthMeasure(name: "heart-rate", unit: "count/min", what: "heart rate"),
        HealthMeasure(name: "resting-heart-rate", unit: "count/min", what: "resting heart rate"),
        HealthMeasure(name: "walking-heart-rate", unit: "count/min", what: "average heart rate walking"),
        HealthMeasure(name: "hrv", unit: "ms", what: "heart rate variability (SDNN)"),
        HealthMeasure(name: "respiratory-rate", unit: "count/min", what: "breaths a minute"),
        HealthMeasure(name: "oxygen", unit: "%", what: "blood oxygen"),
        HealthMeasure(name: "weight", unit: "kg", what: "body weight"),
        HealthMeasure(name: "body-fat", unit: "%", what: "body fat"),
        HealthMeasure(name: "height", unit: "cm", what: "height"),
        HealthMeasure(name: "bmi", unit: "count", what: "body mass index"),
        HealthMeasure(name: "vo2max", unit: "mL/kg/min", what: "cardio fitness"),
        HealthMeasure(name: "temperature", unit: "degC", what: "body temperature"),
        HealthMeasure(name: "wrist-temperature", unit: "degC", what: "wrist temperature asleep"),
        HealthMeasure(name: "glucose", unit: "mg/dL", what: "blood glucose"),
        HealthMeasure(name: "systolic", unit: "mmHg", what: "blood pressure, systolic"),
        HealthMeasure(name: "diastolic", unit: "mmHg", what: "blood pressure, diastolic"),
        HealthMeasure(name: "walking-speed", unit: "km/h", what: "walking speed"),
        HealthMeasure(name: "noise", unit: "dBA", what: "sound level around the person"),
    ]

    static func named(_ name: String) -> HealthMeasure? { all.first { $0.name == name } }
}

/// What a span of a measure came to: a total for a measure that adds up (steps), an average with
/// its low and high for one that does not (heart rate). Health merges its sources itself, so a
/// step the watch and the phone both counted is one step.
struct HealthReading: Sendable, Equatable {
    var start: Date
    var end: Date
    var sum: Double?
    var average: Double?
    var low: Double?
    var high: Double?

    var isEmpty: Bool { sum == nil && average == nil && low == nil && high == nil }
}

/// One reading as it was taken.
struct HealthSample: Sendable, Equatable {
    var value: Double
    var start: Date
    var end: Date
    var source: String
}

/// What `--by` cuts a span into.
enum HealthBucket: String, Sendable, Equatable, CaseIterable {
    case hour, day, week, month

    var components: DateComponents {
        switch self {
        case .hour: DateComponents(hour: 1)
        case .day: DateComponents(day: 1)
        case .week: DateComponents(day: 7)
        case .month: DateComponents(month: 1)
        }
    }

    /// About how long one is, for counting how many a span makes.
    var seconds: TimeInterval {
        switch self {
        case .hour: 3600
        case .day: 86400
        case .week: 7 * 86400
        case .month: 30 * 86400
        }
    }
}

enum SleepStage: String, Sendable, Equatable {
    case inBed = "in bed"
    case awake
    case core
    case deep
    case rem = "REM"
    /// Asleep, from a source that does not say which stage.
    case asleep
}

/// One stretch of a night as one source recorded it.
struct SleepInterval: Sendable, Equatable {
    var source: String
    var stage: SleepStage
    var start: Date
    var end: Date
}

struct WorkoutRecord: Sendable, Equatable {
    var activity: String
    var start: Date
    var end: Date
    var duration: TimeInterval
    /// Kilocalories burned moving.
    var energy: Double?
    /// Kilometres.
    var distance: Double?
    /// Average beats a minute.
    var heartRate: Double?
    var source: String
}

/// The person's Health data, read only: HealthKit on the phone, a fake in the suites.
protocol HealthSource: Sendable {
    /// The span as one reading, or cut into `bucket`s counted from `anchor`; a bucket with nothing
    /// in it is left out.
    func readings(_ measure: String, from: Date, to: Date, by bucket: HealthBucket?, anchor: Date) async throws -> [HealthReading]
    func latest(_ measure: String) async throws -> HealthSample?
    /// The stretches that overlap the span, oldest first, at most `limit`.
    func sleep(from: Date, to: Date, limit: Int) async throws -> [SleepInterval]
    /// The workouts that began in the span, newest first, at most `limit`.
    func workouts(from: Date, to: Date, limit: Int) async throws -> [WorkoutRecord]
}

/// `topo health`: read what Health keeps. Nothing is written, and nothing here is in a widget's
/// or a remote call's allowlist: a person's health is read by the mind on their own phone, in a
/// turn of theirs.
struct HealthTool: Tool {
    let source: any HealthSource
    let authorizer: any Authorizer
    let broker: PermissionBroker
    /// Where Topo stands: Health's sheet is shown only with Topo on the screen.
    var state: @MainActor () -> UIApplication.State = { UIApplication.shared.applicationState }
    var now: @Sendable () -> Date = { Date() }
    var calendar: Calendar = .autoupdatingCurrent

    /// At most this many `--by` lines in one answer.
    static let buckets = 400
    /// At most this many stretches of sleep are read, and this many days of them asked for.
    static let stretches = 4000
    static let nightsMost = 62
    /// At most this many workouts are listed.
    static let listed = 100
    /// What `day` reads.
    static let glance = ["steps", "distance", "flights", "active-energy", "exercise", "stand",
                         "resting-heart-rate", "heart-rate", "hrv", "weight"]

    let name = "health"
    let summary = "read the person's Health data: activity, heart, body, sleep, workouts (read only)"
    let usage = """
    topo health types                                 the measures Topo can read, each with the unit its answers are in
    topo health day [DATE]                            a day at a glance (today): steps, distance, energy, exercise, heart, weight
    topo health read MEASURE [--from DATE] [--to DATE] [--by hour|day|week|month]
                                                      the span's total, or its average with the low and the high
                                                      (today so far); with --by, one line for each hour, day, week or month
    topo health latest MEASURE                        the newest reading, when it was taken, and what took it
    topo health sleep [--from DATE] [--to DATE]       each night by stage, one line for each source (last night);
                                                      a DATE that is a day is the night that ends on it
    topo health workouts [--from DATE] [--to DATE]    the workouts in the span (the last 7 days), newest first

    A DATE is 2026-09-27, 2026-09-27T14:30 or 2026-09-27T14:30:00-07:00; a --to that is a day runs to its end.
    Health does not tell an app which kinds of data the person refused it, so an empty answer is either no
    data or no leave to read it.
    """

    enum Call: Equatable {
        case types
        case day(from: Date, to: Date)
        case read(measure: HealthMeasure, from: Date, to: Date, by: HealthBucket?)
        case latest(measure: HealthMeasure)
        case sleep(from: Date, to: Date)
        case workouts(from: Date, to: Date)
    }

    /// Health's sheet cannot go up behind another app, and a request made there answers as if it
    /// had: so a call that would raise it from the background says so instead.
    static let offScreen = ToolReply.denied(
        "topo: Topo has not asked for Health yet, and the sheet that asks is shown only with Topo on the screen. Ask the person to open Topo, then call again.\n")
    /// The request came back with nothing settled.
    static let unsettled = ToolReply.denied(
        "topo: Health's sheet did not finish, so Topo has been allowed nothing yet. Ask the person to open Topo, then call again.\n")
    static let unreadable =
        "Health does not say whether Topo was refused a kind of data: if there should be some, the person can look in the Health app, under their picture › Apps › Topo."

    func run(_ arguments: [String]) async -> ToolReply {
        if let call = try? parse(arguments), call != .types, PermissionBroker.unasked == nil,
           await authorizer.access() == .undetermined, await state() == .background {
            return Self.offScreen
        }
        let reply = await PhoneTool.run({ (call: Call) -> (any Authorizer)? in
            call == .types ? nil : authorizer
        }, broker: broker, usage: usage, parse: { try parse(arguments) }) { call in
            switch call {
            case .types:
                return .ok(HealthMeasure.all.map { PhoneTool.line([$0.name, $0.unit, $0.what]) }.joined(separator: "\n") + "\n")
            case let .day(from, to):
                var lines: [String] = []
                for name in Self.glance {
                    guard let measure = HealthMeasure.named(name),
                          let reading = try await source.readings(name, from: from, to: to, by: nil, anchor: from).first,
                          let said = Self.said(reading, in: measure) else { continue }
                    lines.append("\(name): \(said)")
                }
                return .ok(PhoneTool.lines(lines, none: "Health has nothing for \(ToolDates.day(from, in: calendar.timeZone)) that Topo may read. \(Self.unreadable)"))
            case let .read(measure, from, to, bucket):
                let readings = try await source.readings(measure.name, from: from, to: to, by: bucket,
                                                         anchor: calendar.startOfDay(for: from))
                let lines: [String] = readings.compactMap { reading in
                    guard let said = Self.said(reading, in: measure) else { return nil }
                    guard let bucket else { return "\(measure.name): \(said)" }
                    let start = bucket == .hour ? ToolDates.write(reading.start, in: calendar.timeZone)
                        : ToolDates.day(reading.start, in: calendar.timeZone)
                    return PhoneTool.line([start, said])
                }
                return .ok(PhoneTool.lines(lines, none: "Health has no \(measure.name) in that span that Topo may read. \(Self.unreadable)"))
            case let .latest(measure):
                guard let sample = try await source.latest(measure.name) else {
                    return .ok("Health has no \(measure.name) that Topo may read. \(Self.unreadable)\n")
                }
                return .ok(PhoneTool.line(["\(Self.number(sample.value)) \(measure.unit)",
                                           ToolDates.write(sample.end, in: calendar.timeZone), sample.source]) + "\n")
            case let .sleep(from, to):
                let stretches = try await source.sleep(from: from, to: to, limit: Self.stretches)
                var lines = Self.nights(stretches, calendar: calendar)
                if stretches.count >= Self.stretches { lines.append("only the first \(Self.stretches) stretches were read; ask for a shorter span") }
                return .ok(PhoneTool.lines(lines, none: "Health has no sleep in that span that Topo may read. \(Self.unreadable)"))
            case let .workouts(from, to):
                let workouts = try await source.workouts(from: from, to: to, limit: Self.listed)
                var lines = workouts.map { workout in
                    PhoneTool.line([
                        ToolDates.write(workout.start, in: calendar.timeZone), workout.activity, Self.span(workout.duration),
                        workout.distance.map { "\(Self.number($0)) km" }, workout.energy.map { "\(Self.number($0)) kcal" },
                        workout.heartRate.map { "avg \(Self.number($0)) count/min" }, workout.source,
                    ])
                }
                if workouts.count >= Self.listed { lines.append("only the newest \(Self.listed) are listed; ask for a shorter span") }
                return .ok(PhoneTool.lines(lines, none: "Health has no workouts in that span that Topo may read. \(Self.unreadable)"))
            }
        }
        // Reading cannot be seen refused, so a refusal here is a request that settled nothing.
        if reply.status == ToolReply.denied, await authorizer.access() == .undetermined { return Self.unsettled }
        return reply
    }

    /// A reading in its measure's unit: `8432 count`, or `avg 62, low 48, high 121 count/min`.
    static func said(_ reading: HealthReading, in measure: HealthMeasure) -> String? {
        if let sum = reading.sum { return "\(number(sum)) \(measure.unit)" }
        let parts = [reading.average.map { "avg \(number($0))" }, reading.low.map { "low \(number($0))" },
                     reading.high.map { "high \(number($0))" }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: ", ") + " \(measure.unit)"
    }

    /// A number to two places at most, a whole one with none.
    static func number(_ value: Double) -> String {
        guard value.isFinite, abs(value) < 1e15 else { return "\(value)" }
        let rounded = (value * 100).rounded() / 100
        return rounded == rounded.rounded() ? String(Int(rounded)) : String(rounded)
    }

    /// `7h 12m`, `58m`.
    static func span(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < 1e9 else { return "0m" }
        let minutes = Int((seconds / 60).rounded())
        return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
    }

    /// One line for each night and source: a source's stretches are added up beside no other's,
    /// since a watch and a phone record the same night. A night runs from 18:00 to 18:00 and is
    /// named for the day it ends on, so an afternoon nap stays in its own day.
    static func nights(_ stretches: [SleepInterval], calendar: Calendar) -> [String] {
        struct Key: Hashable {
            var night: String
            var source: String
        }
        struct Night {
            var first: Date
            var last: Date
            var seconds: [SleepStage: TimeInterval] = [:]
        }
        var nights: [Key: Night] = [:]
        for stretch in stretches where stretch.end > stretch.start {
            let key = Key(night: ToolDates.day(stretch.start.addingTimeInterval(6 * 3600), in: calendar.timeZone), source: stretch.source)
            var night = nights[key] ?? Night(first: stretch.start, last: stretch.end)
            night.first = min(night.first, stretch.start)
            night.last = max(night.last, stretch.end)
            night.seconds[stretch.stage, default: 0] += stretch.end.timeIntervalSince(stretch.start)
            nights[key] = night
        }
        return nights.sorted { ($0.key.night, $0.key.source) < ($1.key.night, $1.key.source) }.map { key, night in
            let staged: [SleepStage] = [.core, .deep, .rem, .asleep]
            let asleep = staged.reduce(0) { $0 + (night.seconds[$1] ?? 0) }
            let stages = staged.compactMap { stage in night.seconds[stage].map { "\(stage.rawValue) \(span($0))" } }
            return PhoneTool.line([
                key.night, key.source,
                asleep > 0 ? "asleep \(span(asleep)) (\(stages.joined(separator: ", ")))" : nil,
                night.seconds[.awake].map { "awake \(span($0))" },
                night.seconds[.inBed].map { "in bed \(span($0))" },
                "from \(ToolDates.write(night.first, in: calendar.timeZone)) to \(ToolDates.write(night.last, in: calendar.timeZone))",
            ])
        }
    }

    /// The call the arguments make, or why they make none: nothing here needs the permission.
    func parse(_ arguments: [String]) throws -> Call {
        let parsed = try Arguments(arguments, options: ["from", "to", "by"])
        let words = parsed.words
        let today = calendar.startOfDay(for: now())
        switch (words.first, words.count) {
        case ("types", 1):
            try parsed.only([], for: "types")
            return .types
        case ("day", 1), ("day", 2):
            try parsed.only([], for: "day")
            var start = today
            if words.count == 2 {
                guard let reading = ToolDates.read(words[1], in: calendar.timeZone), !reading.hasTime else {
                    throw ToolFailure("\(words[1]) is not a day; write it as 2026-09-27", status: ToolReply.usage)
                }
                start = reading.date
            }
            return try .day(from: start, to: dayAfter(start))
        case ("read", 2):
            let measure = try known(words[1])
            var bucket: HealthBucket?
            if let by = parsed.options["by"] {
                guard let named = HealthBucket(rawValue: by) else {
                    throw ToolFailure("--by \(by) is not one of hour, day, week, month", status: ToolReply.usage)
                }
                bucket = named
            }
            let (from, to) = try range(parsed, fallback: today)
            if let bucket, to.timeIntervalSince(from) / bucket.seconds > Double(Self.buckets) {
                throw ToolFailure("that is more than \(Self.buckets) lines; ask for a shorter span or a wider --by", status: ToolReply.usage)
            }
            return .read(measure: measure, from: from, to: to, by: bucket)
        case ("latest", 2):
            try parsed.only([], for: "latest")
            return try .latest(measure: known(words[1]))
        case ("sleep", 1):
            try parsed.only(["from", "to"], for: "sleep")
            let (from, to) = try nightRange(parsed, today: today)
            guard to.timeIntervalSince(from) <= Double(Self.nightsMost) * 86400 else {
                throw ToolFailure("that is more than \(Self.nightsMost) days of sleep; ask for a shorter span", status: ToolReply.usage)
            }
            return .sleep(from: from, to: to)
        case ("workouts", 1):
            try parsed.only(["from", "to"], for: "workouts")
            let (from, to) = try range(parsed, fallback: today.addingTimeInterval(-7 * 86400))
            return .workouts(from: from, to: to)
        default:
            throw Misuse("health takes types, day, read, latest, sleep or workouts")
        }
    }

    private func known(_ name: String) throws -> HealthMeasure {
        guard let measure = HealthMeasure.named(name) else {
            throw ToolFailure("no measure named \(name); topo health types lists them", status: ToolReply.usage)
        }
        return measure
    }

    private func dayAfter(_ day: Date) throws -> Date {
        guard let next = calendar.date(byAdding: .day, value: 1, to: day) else {
            throw ToolFailure("that day has no day after it", status: ToolReply.usage)
        }
        return next
    }

    /// `--from` to `--to` for sleep, where a day names the night that ends on it: such a `--from`
    /// begins at 18:00 the evening before and such a `--to` ends at 18:00, so no night is cut.
    private func nightRange(_ parsed: Arguments, today: Date) throws -> (Date, Date) {
        func evening(before day: Date) throws -> Date {
            guard let eve = calendar.date(byAdding: .day, value: -1, to: day) else {
                throw ToolFailure("that day has no day before it", status: ToolReply.usage)
            }
            return try evening(of: eve)
        }
        func evening(of day: Date) throws -> Date {
            guard let six = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: day) else {
                throw ToolFailure("that day has no evening", status: ToolReply.usage)
            }
            return six
        }
        func isDay(_ option: String) -> Bool {
            parsed.options[option].flatMap { ToolDates.read($0, in: calendar.timeZone) }?.hasTime == false
        }
        var (from, to) = try range(parsed, fallback: today)
        if parsed.options["from"] == nil || isDay("from") { from = try evening(before: from) }
        if isDay("to") { to = try evening(of: calendar.startOfDay(for: to.addingTimeInterval(-1))) }
        return (from, to)
    }

    /// `--from` to `--to`: from `fallback` where none is said (or from the start of the `--to`
    /// day, when that is earlier), to now where none is said. A `--to` that is a day runs to
    /// that day's end.
    private func range(_ parsed: Arguments, fallback: Date) throws -> (Date, Date) {
        func read(_ option: String) throws -> ToolDates.Reading? {
            guard let text = parsed.options[option] else { return nil }
            guard let reading = ToolDates.read(text, in: calendar.timeZone) else {
                throw ToolFailure("--\(option) \(text) is not a date; write it as 2026-09-27, 2026-09-27T14:30 or 2026-09-27T14:30:00-07:00", status: ToolReply.usage)
            }
            return reading
        }
        var to = now()
        if let reading = try read("to") { to = try reading.hasTime ? reading.date : dayAfter(reading.date) }
        let from = try read("from")?.date ?? min(fallback, calendar.startOfDay(for: to.addingTimeInterval(-1)))
        guard from < to else {
            throw ToolFailure("the span ends before it begins", status: ToolReply.usage)
        }
        return (from, to)
    }
}

/// Health's read permission. HealthKit says only whether the sheet still has something to ask,
/// never what the person answered, so this stands at granted once they have been asked: a kind
/// they refused reads as no data. A device with no Health stands at granted too, and the source
/// says what is wrong.
struct HealthAuthorizer: Authorizer {
    let name = "Health"

    func access() async -> Access {
        guard HKHealthStore.isHealthDataAvailable() else { return .granted }
        return await withCheckedContinuation { continuation in
            HealthKitSource.store.getRequestStatusForAuthorization(toShare: [], read: HealthKitSource.reads) { status, error in
                // An error (a build with no HealthKit entitlement, a store that cannot be read) is
                // not a sheet unasked: the read goes on and says what is wrong itself.
                continuation.resume(returning: status == .unnecessary || error != nil ? .granted : .undetermined)
            }
        }
    }

    func request() async -> Bool {
        (try? await HealthKitSource.store.requestAuthorization(toShare: [], read: HealthKitSource.reads)) != nil
    }
}

/// HealthKit, through its async queries, which run off the caller's thread and stop when their
/// task is cancelled. Statistics are asked only for the options a type's aggregation takes and
/// read only in a unit the type is compatible with: HealthKit raises an exception for either
/// mismatch, not an error.
final class HealthKitSource: HealthSource {
    static let store = HKHealthStore()

    /// The HealthKit type and unit behind a measure; `scale` takes the unit's number to the one
    /// the measure is said in (metres to kilometres, a fraction to a percentage).
    struct Quantity {
        let identifier: HKQuantityTypeIdentifier
        let unit: HKUnit
        let scale: Double

        init(_ identifier: HKQuantityTypeIdentifier, _ unit: HKUnit, _ scale: Double = 1) {
            self.identifier = identifier
            self.unit = unit
            self.scale = scale
        }

        /// The number the measure is said in, or nil for a quantity of another kind.
        func value(_ held: HKQuantity) -> Double? {
            held.is(compatibleWith: unit) ? held.doubleValue(for: unit) * scale : nil
        }
    }

    static var quantities: [String: Quantity] {
        let perMinute = HKUnit.count().unitDivided(by: .minute())
        let kilograms = HKUnit.gramUnit(with: .kilo)
        let table: [String: Quantity] = [
            "steps": Quantity(.stepCount, .count()),
            "distance": Quantity(.distanceWalkingRunning, .meter(), 0.001),
            "cycling-distance": Quantity(.distanceCycling, .meter(), 0.001),
            "swimming-distance": Quantity(.distanceSwimming, .meter(), 0.001),
            "flights": Quantity(.flightsClimbed, .count()),
            "active-energy": Quantity(.activeEnergyBurned, .kilocalorie()),
            "resting-energy": Quantity(.basalEnergyBurned, .kilocalorie()),
            "exercise": Quantity(.appleExerciseTime, .minute()),
            "stand": Quantity(.appleStandTime, .minute()),
            "daylight": Quantity(.timeInDaylight, .minute()),
            "water": Quantity(.dietaryWater, .literUnit(with: .milli)),
            "caffeine": Quantity(.dietaryCaffeine, .gramUnit(with: .milli)),
            "energy-eaten": Quantity(.dietaryEnergyConsumed, .kilocalorie()),
            "heart-rate": Quantity(.heartRate, perMinute),
            "resting-heart-rate": Quantity(.restingHeartRate, perMinute),
            "walking-heart-rate": Quantity(.walkingHeartRateAverage, perMinute),
            "hrv": Quantity(.heartRateVariabilitySDNN, .secondUnit(with: .milli)),
            "respiratory-rate": Quantity(.respiratoryRate, perMinute),
            "oxygen": Quantity(.oxygenSaturation, .percent(), 100),
            "weight": Quantity(.bodyMass, kilograms),
            "body-fat": Quantity(.bodyFatPercentage, .percent(), 100),
            "height": Quantity(.height, .meter(), 100),
            "bmi": Quantity(.bodyMassIndex, .count()),
            "vo2max": Quantity(.vo2Max, HKUnit.literUnit(with: .milli).unitDivided(by: kilograms.unitMultiplied(by: .minute()))),
            "temperature": Quantity(.bodyTemperature, .degreeCelsius()),
            "wrist-temperature": Quantity(.appleSleepingWristTemperature, .degreeCelsius()),
            "glucose": Quantity(.bloodGlucose, HKUnit.gramUnit(with: .milli).unitDivided(by: .literUnit(with: .deci))),
            "systolic": Quantity(.bloodPressureSystolic, .millimeterOfMercury()),
            "diastolic": Quantity(.bloodPressureDiastolic, .millimeterOfMercury()),
            "walking-speed": Quantity(.walkingSpeed, HKUnit.meter().unitDivided(by: .second()), 3.6),
            "noise": Quantity(.environmentalAudioExposure, .decibelAWeightedSoundPressureLevel()),
        ]
        return table
    }

    /// Everything the sheet asks to read: every measure, sleep, and workouts. Nothing is shared.
    static var reads: Set<HKObjectType> {
        var types: Set<HKObjectType> = [HKCategoryType(.sleepAnalysis), HKObjectType.workoutType()]
        for quantity in quantities.values { types.insert(HKQuantityType(quantity.identifier)) }
        return types
    }

    /// What a type's aggregation takes: a total of what adds up, an average with its ends of the rest.
    static func options(_ quantity: Quantity) -> HKStatisticsOptions {
        HKQuantityType(quantity.identifier).aggregationStyle == .cumulative ? .cumulativeSum : [.discreteAverage, .discreteMin, .discreteMax]
    }

    func readings(_ measure: String, from: Date, to: Date, by bucket: HealthBucket?, anchor: Date) async throws -> [HealthReading] {
        let quantity = try Self.known(measure)
        let type = HKQuantityType(quantity.identifier)
        let options = Self.options(quantity)
        let summed = options == .cumulativeSum
        let predicate: HKSamplePredicate<HKQuantitySample> = .quantitySample(
            type: type, predicate: HKQuery.predicateForSamples(withStart: from, end: to, options: .strictStartDate))
        let statistics: [HKStatistics]
        do {
            if let bucket {
                let descriptor = HKStatisticsCollectionQueryDescriptor(predicate: predicate, options: options, anchorDate: anchor,
                                                                       intervalComponents: bucket.components)
                statistics = try await descriptor.result(for: Self.store).statistics()
            } else {
                let descriptor = HKStatisticsQueryDescriptor(predicate: predicate, options: options)
                statistics = try await [descriptor.result(for: Self.store)].compactMap { $0 }
            }
        } catch let error as HKError where error.code == .errorNoData {
            return []
        } catch {
            throw Self.said(error)
        }
        func value(_ given: HKQuantity?) -> Double? {
            given.flatMap(quantity.value)
        }
        return statistics.sorted { $0.startDate < $1.startDate }.compactMap { one in
            let reading = HealthReading(start: one.startDate, end: one.endDate,
                                        sum: summed ? value(one.sumQuantity()) : nil,
                                        average: summed ? nil : value(one.averageQuantity()),
                                        low: summed ? nil : value(one.minimumQuantity()),
                                        high: summed ? nil : value(one.maximumQuantity()))
            return reading.isEmpty ? nil : reading
        }
    }

    func latest(_ measure: String) async throws -> HealthSample? {
        let quantity = try Self.known(measure)
        let predicate: HKSamplePredicate<HKQuantitySample> = .quantitySample(type: HKQuantityType(quantity.identifier), predicate: nil)
        let descriptor = HKSampleQueryDescriptor(predicates: [predicate], sortDescriptors: [SortDescriptor(\.endDate, order: .reverse)], limit: 1)
        let samples: [HKQuantitySample]
        do {
            samples = try await descriptor.result(for: Self.store)
        } catch let error as HKError where error.code == .errorNoData {
            return nil
        } catch {
            throw Self.said(error)
        }
        guard let sample = samples.first, let value = quantity.value(sample.quantity) else { return nil }
        return HealthSample(value: value, start: sample.startDate,
                            end: sample.endDate, source: sample.sourceRevision.source.name)
    }

    func sleep(from: Date, to: Date, limit: Int) async throws -> [SleepInterval] {
        try Self.available()
        let predicate: HKSamplePredicate<HKCategorySample> = .categorySample(
            type: HKCategoryType(.sleepAnalysis), predicate: HKQuery.predicateForSamples(withStart: from, end: to, options: []))
        let descriptor = HKSampleQueryDescriptor(predicates: [predicate], sortDescriptors: [SortDescriptor(\.startDate)], limit: limit)
        let samples: [HKCategorySample]
        do {
            samples = try await descriptor.result(for: Self.store)
        } catch let error as HKError where error.code == .errorNoData {
            return []
        } catch {
            throw Self.said(error)
        }
        return samples.compactMap { sample in
            guard let stage = Self.stage(sample.value) else { return nil }
            return SleepInterval(source: sample.sourceRevision.source.name, stage: stage, start: sample.startDate, end: sample.endDate)
        }
    }

    func workouts(from: Date, to: Date, limit: Int) async throws -> [WorkoutRecord] {
        try Self.available()
        let predicate: HKSamplePredicate<HKWorkout> = .workout(HKQuery.predicateForSamples(withStart: from, end: to, options: .strictStartDate))
        let descriptor = HKSampleQueryDescriptor(predicates: [predicate], sortDescriptors: [SortDescriptor(\.startDate, order: .reverse)], limit: limit)
        let workouts: [HKWorkout]
        do {
            workouts = try await descriptor.result(for: Self.store)
        } catch let error as HKError where error.code == .errorNoData {
            return []
        } catch {
            throw Self.said(error)
        }
        let perMinute = HKUnit.count().unitDivided(by: .minute())
        return workouts.map { workout in
            func sum(_ identifier: HKQuantityTypeIdentifier, _ unit: HKUnit) -> Double? {
                guard let quantity = workout.statistics(for: HKQuantityType(identifier))?.sumQuantity(), quantity.is(compatibleWith: unit) else { return nil }
                return quantity.doubleValue(for: unit)
            }
            let metres = sum(.distanceWalkingRunning, .meter()) ?? sum(.distanceCycling, .meter()) ?? sum(.distanceSwimming, .meter())
            let beats = workout.statistics(for: HKQuantityType(.heartRate))?.averageQuantity()
            return WorkoutRecord(
                activity: Self.activity(workout.workoutActivityType), start: workout.startDate, end: workout.endDate,
                duration: workout.duration, energy: sum(.activeEnergyBurned, .kilocalorie()), distance: metres.map { $0 / 1000 },
                heartRate: beats.flatMap { $0.is(compatibleWith: perMinute) ? $0.doubleValue(for: perMinute) : nil },
                source: workout.sourceRevision.source.name)
        }
    }

    private static func available() throws {
        guard HKHealthStore.isHealthDataAvailable() else { throw ToolFailure("Health is not available on this device") }
    }

    private static func known(_ measure: String) throws -> Quantity {
        try available()
        guard let quantity = quantities[measure] else { throw ToolFailure("no measure named \(measure)") }
        return quantity
    }

    /// HealthKit's error as the sentence the call answers with. Health is encrypted while the
    /// phone is locked, which a turn behind the lock meets.
    private static func said(_ error: any Error) -> any Error {
        guard let health = error as? HKError else { return error }
        switch health.code {
        case .errorDatabaseInaccessible:
            return ToolFailure("Health is locked while the phone is; ask again once the person has unlocked it")
        case .errorHealthDataUnavailable:
            return ToolFailure("Health is not available on this device")
        case .errorHealthDataRestricted:
            return ToolFailure("Health is restricted on this phone by whoever manages it, so Topo cannot read it")
        case .errorAuthorizationNotDetermined:
            return ToolFailure("Health has not been asked for that kind of data yet; ask the person to open Topo, then call again")
        default:
            return error
        }
    }

    private static func stage(_ value: Int) -> SleepStage? {
        guard let analysis = HKCategoryValueSleepAnalysis(rawValue: value) else { return nil }
        switch analysis {
        case .inBed: return .inBed
        case .awake: return .awake
        case .asleepCore: return .core
        case .asleepDeep: return .deep
        case .asleepREM: return .rem
        case .asleepUnspecified: return .asleep
        @unknown default: return nil
        }
    }

    private static func activity(_ type: HKWorkoutActivityType) -> String {
        switch type {
        case .running: "running"
        case .walking: "walking"
        case .hiking: "hiking"
        case .cycling: "cycling"
        case .swimming: "swimming"
        case .yoga: "yoga"
        case .pilates: "pilates"
        case .functionalStrengthTraining: "functional strength training"
        case .traditionalStrengthTraining: "strength training"
        case .coreTraining: "core training"
        case .highIntensityIntervalTraining: "high intensity interval training"
        case .mixedCardio: "mixed cardio"
        case .elliptical: "elliptical"
        case .rowing: "rowing"
        case .stairClimbing: "stair climbing"
        case .cardioDance: "dance"
        case .socialDance: "dance"
        case .flexibility: "flexibility"
        case .cooldown: "cooldown"
        case .mindAndBody: "mind and body"
        case .climbing: "climbing"
        case .tennis: "tennis"
        case .pickleball: "pickleball"
        case .soccer: "soccer"
        case .basketball: "basketball"
        case .golf: "golf"
        case .surfingSports: "surfing"
        case .paddleSports: "paddling"
        case .snowboarding: "snowboarding"
        case .downhillSkiing: "downhill skiing"
        case .crossCountrySkiing: "cross-country skiing"
        case .other: "other"
        default: "activity \(type.rawValue)"
        }
    }
}
