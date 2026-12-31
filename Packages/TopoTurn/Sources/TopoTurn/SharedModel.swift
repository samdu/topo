import Foundation
import Observation
import TopoCore

/// The conversation's model as this device holds it: a copy of the choice in the zone
/// (`ModelChoice`), kept in the defaults so it is drawn and asked before any read.
///
/// The last choice the person made wins, on whichever device. The record says it, and the copy
/// stands over the record only while it holds a choice made here, later than the record's, that
/// the record has not been given yet (`isUnsaid`, kept between launches with when it was made).
/// So a device whose copy is behind takes the record's and never writes its own over it.
///
/// `model` is observed: a view that draws it is drawn again when another device's choice is taken.
@MainActor
@Observable
public final class SharedModel {
    /// Where the copy is kept, as the family's alias (`ClaudeModel.rawValue`).
    public nonisolated static let key = "model"
    /// When the choice the record has not been given was made; absent when there is none.
    nonisolated static let unsaidKey = "model.unsaid"
    /// The longest a choice that cannot be saved waits between tries.
    static let longestWait: TimeInterval = 300

    private let defaults: UserDefaults
    private let database: any RecordDatabase
    private let now: () -> Date
    private let uptime: () -> TimeInterval
    /// Counts what makes a read of the record begun earlier older than the copy: a choice made
    /// here, one that has landed in the record, and one taken from it.
    @ObservationIgnored public private(set) var changes = 0
    /// The save under way, which goes on to say whatever is chosen while it is out.
    @ObservationIgnored private var saying: Task<Void, Never>?
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var notBefore: TimeInterval = -.infinity
    /// The copy, nil where no choice was ever made or taken: read from the defaults once, and
    /// written to them at each change (`keep`).
    private var kept: ClaudeModel?

    /// `now` is when a choice is made, set against other devices' choices; `uptime` is what the
    /// wait between tries is measured on. Tests move both.
    public init(defaults: UserDefaults, database: any RecordDatabase, now: @escaping () -> Date = { Date() },
                uptime: @escaping () -> TimeInterval = PrimaryLease.continuousUptime) {
        self.defaults = defaults
        self.database = database
        self.now = now
        self.uptime = uptime
        kept = defaults.string(forKey: Self.key).flatMap(ClaudeModel.init(setting:))
    }

    public var model: ClaudeModel { kept ?? .default }

    private func keep(_ model: ClaudeModel) {
        kept = model
        defaults.set(model.rawValue, forKey: Self.key)
    }

    private var unsaidSince: Date? {
        get { defaults.object(forKey: Self.unsaidKey) as? Date }
        set { if let newValue { defaults.set(newValue, forKey: Self.unsaidKey) } else { defaults.removeObject(forKey: Self.unsaidKey) } }
    }

    /// Whether the person chose here and the record has not been given it.
    public var isUnsaid: Bool { unsaidSince != nil }

    /// Whether a choice waits to be said and it is time to try again, for a caller that asks on
    /// every read: not while a save is out, and less often the more of them have failed.
    public var needsSaying: Bool { isUnsaid && saying == nil && uptime() >= notBefore }

    /// The person chose `model` on this device; `say(by:)` gives it to the others.
    public func choose(_ model: ClaudeModel) {
        changes += 1
        unsaidSince = now()
        keep(model)
        (failures, notBefore) = (0, -.infinity)
    }

    /// Takes the choice `record` holds (nil: there is none), from a read begun when `changes` was
    /// `since`, unless a later one was made here. True when the model changed. With no record at
    /// all, a setting kept here is left to be said, as older than any choice another device makes.
    @discardableResult
    public func take(_ record: Record?, since: Int) -> Bool {
        guard since == changes else { return false }
        guard let record else {
            if kept != nil, !isUnsaid { unsaidSince = Date(timeIntervalSince1970: 0) }
            return false
        }
        if let mine = unsaidSince, mine >= ModelChoice.made(record) { return false }
        return hold(record)
    }

    /// The copy made what `record` says, with nothing of its own left to say. A record that names
    /// no choice this build knows leaves the copy as it is.
    private func hold(_ record: Record) -> Bool {
        unsaidSince = nil
        guard let said = ModelChoice.said(by: record), said != kept else { return false }
        let was = model
        changes += 1
        keep(said)
        return said != was
    }

    /// One read of the record for a device that reads no log with it (the Mac's menu): its choice
    /// taken, and one made here that waits to be said, said by `device`. A read that fails changes
    /// nothing.
    public func follow(by device: DeviceID) async {
        let since = changes
        if let read = try? await database.fetch([ModelChoice.recordID]) { take(read[ModelChoice.recordID], since: since) }
        if needsSaying { await say(by: device) }
    }

    /// Makes the record say, by `device`, a choice made here, if there is one it has not been
    /// given; a later choice found there is taken instead. A call while a save is out waits for
    /// that one, which says the newest choice before it ends. One that cannot be saved is marked
    /// and stays unsaid. True when the model changed.
    @discardableResult
    public func say(by device: DeviceID) async -> Bool {
        let was = model
        if let saying {
            await saying.value
            return model != was
        }
        let task = Task {
            defer { saying = nil }
            while let at = unsaidSince {
                let began = changes
                do {
                    let later = try await ModelChoice.say(model, at: at, by: device, to: database)
                    (failures, notBefore) = (0, -.infinity)
                    // Chosen again while the save was out: that choice is still to be said.
                    guard began == changes else { continue }
                    changes += 1
                    if let later { _ = hold(later) } else { unsaidSince = nil }
                } catch {
                    Perf.mark("turn.model.unsaid")
                    guard began == changes else { continue }
                    failures += 1
                    notBefore = uptime() + min(5 * pow(2, Double(min(failures, 10))), Self.longestWait)
                    return
                }
            }
        }
        saying = task
        await task.value
        return model != was
    }
}
